/**
 * 聊天输入栏：语音与键盘切换、输入框、「/」指令按钮、「+」扩展面板，输入文字后「+」变为绿色「发送」；按住说话，上滑取消。
 */
library;

import '../../l10n/app_locale.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:speech_to_text/speech_to_text.dart';

import '../styles.dart';
import '../tokens.dart';
import '../widgets.dart';

/** PanelItem：扩展面板的一项；art 用来放自绘图标，为空时显示 icon */
class PanelItem {
  const PanelItem(this.key, this.label, this.icon, {this.art});

  final String key;
  final String label;
  final IconData icon;

  /** art：按主题色自绘的图标 */
  final Widget Function(Color color)? art;
}

/**
 * PromptIcon：提示词自绘图标，一张带星火的卡片，比书签更贴合「模板」的含义
 */
class PromptIcon extends StatelessWidget {
  const PromptIcon({super.key, required this.color, this.size = 22});

  final Color color;
  final double size;

  @override
  Widget build(BuildContext context) => CustomPaint(size: Size.square(size), painter: _PromptPainter(color));
}

class _PromptPainter extends CustomPainter {
  _PromptPainter(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width / 24;
    final stroke = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.6 * s
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final card = RRect.fromRectAndRadius(
      Rect.fromLTWH(3 * s, 5 * s, 16 * s, 14 * s),
      Radius.circular(3.5 * s),
    );
    canvas.drawRRect(card, stroke);
    canvas.drawLine(Offset(6.5 * s, 10.5 * s), Offset(13 * s, 10.5 * s), stroke);
    canvas.drawLine(Offset(6.5 * s, 14 * s), Offset(11.5 * s, 14 * s), stroke);
    // 右上角的四角星，表示提示词/模板
    final star = Path()
      ..moveTo(17.5 * s, 2.5 * s)
      ..lineTo(18.7 * s, 4.8 * s)
      ..lineTo(21 * s, 6 * s)
      ..lineTo(18.7 * s, 7.2 * s)
      ..lineTo(17.5 * s, 9.5 * s)
      ..lineTo(16.3 * s, 7.2 * s)
      ..lineTo(14 * s, 6 * s)
      ..lineTo(16.3 * s, 4.8 * s)
      ..close();
    canvas.drawPath(star, Paint()..color = color);
  }

  @override
  bool shouldRepaint(covariant _PromptPainter oldDelegate) => oldDelegate.color != color;
}

/**
 * ChatInputBar：输入栏
 */
class ChatInputBar extends StatefulWidget {
  const ChatInputBar({
    super.key,
    required this.controller,
    required this.focus,
    required this.onSend,
    required this.panel,
    required this.onPanel,
    this.showSlash = true,
    this.quote = '',
    this.onClearQuote,
    this.attachments = const [],
    this.onPasteImage,
    this.onImageInserted,
  });

  final TextEditingController controller;
  final FocusNode focus;
  final VoidCallback onSend;
  final List<PanelItem> panel;
  final void Function(String key) onPanel;
  final bool showSlash;
  final String quote;
  final VoidCallback? onClearQuote;

  /** onPasteImage：长按输入框菜单里的「粘贴图片」 */
  final VoidCallback? onPasteImage;

  /** onImageInserted：输入法（剪贴板、表情图）插入的图片 */
  final void Function(KeyboardInsertedContent content)? onImageInserted;

  /** 待发送的附件（名称与进度文字），点击移除 */
  final List<({String name, String status, VoidCallback remove})> attachments;

  @override
  State<ChatInputBar> createState() => _ChatInputBarState();
}

class _ChatInputBarState extends State<ChatInputBar> {
  bool _voice = false;
  bool _panel = false;
  bool _listening = false;
  bool _cancelZone = false;
  SpeechToText? _stt;
  String _heard = '';

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onText);
    widget.focus.addListener(_onFocus);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onText);
    widget.focus.removeListener(_onFocus);
    unawaited(_stt?.cancel());
    super.dispose();
  }

  void _onText() => setState(() {});

  /** _onFocus：键盘弹出时收起扩展面板 */
  void _onFocus() {
    if (widget.focus.hasFocus && _panel) setState(() => _panel = false);
  }

  bool get _hasText => widget.controller.text.trim().isNotEmpty || widget.attachments.isNotEmpty;

  /** _togglePanel：展开或收起扩展面板 */
  void _togglePanel() {
    setState(() => _panel = !_panel);
    if (_panel) widget.focus.unfocus();
  }

  /** _toggleVoice：切换语音与键盘 */
  void _toggleVoice() {
    setState(() {
      _voice = !_voice;
      _panel = false;
    });
    if (_voice) {
      widget.focus.unfocus();
    } else {
      widget.focus.requestFocus();
    }
  }

  /**
   * _startListen：按下开始识别
   *
   * 处理流程：
   * 1、首次使用时初始化系统语音识别，不可用时提示
   * 2、识别结果实时显示在浮层
   */
  Future<void> _startListen() async {
    // 1、初始化
    final stt = _stt ??= SpeechToText();
    final ok = await stt.initialize(onError: (_) {});
    if (!mounted) return;
    if (!ok) {
      toast(context, pdTr('语音识别不可用，请检查麦克风权限'));
      return;
    }
    unawaited(HapticFeedback.lightImpact());
    setState(() {
      _listening = true;
      _heard = '';
      _cancelZone = false;
    });
    // 2、识别
    await stt.listen(
      onResult: (r) {
        if (mounted) setState(() => _heard = r.recognizedWords);
      },
      listenOptions: SpeechListenOptions(partialResults: true, listenMode: ListenMode.dictation, localeId: 'zh_CN'),
    );
  }

  /** _endListen：松开结束，结果放进输入框（上滑松开则取消） */
  Future<void> _endListen() async {
    if (!_listening) return;
    final cancel = _cancelZone;
    setState(() => _listening = false);
    if (cancel) {
      await _stt?.cancel();
      return;
    }
    await _stt?.stop();
    await Future<void>.delayed(const Duration(milliseconds: 300));
    if (!mounted || _heard.trim().isEmpty) return;
    final t = widget.controller.text;
    widget.controller.text = t.isEmpty ? _heard.trim() : '$t${_heard.trim()}';
    widget.controller.selection = TextSelection.collapsed(offset: widget.controller.text.length);
    setState(() => _voice = false);
    widget.focus.requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.pd;
    final st = context.style;
    final r = st.flatAgent ? 22.0 : st.smallRadius.clamp(4.0, 14.0);
    final inputBorder = OutlineInputBorder(
      borderRadius: BorderRadius.circular(r),
      borderSide: st.outline > 0 ? BorderSide(color: c.divider, width: 0.8) : BorderSide.none,
    );
    final bar = Container(
      decoration: BoxDecoration(
        color: c.bar,
        border: st.flatAgent ? null : Border(top: BorderSide(color: c.divider, width: PdSize.divider)),
      ),
      child: SafeArea(
        top: false,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          if (widget.quote.isNotEmpty) _QuoteLine(text: widget.quote, onClear: widget.onClearQuote),
          if (widget.attachments.isNotEmpty) _Attachments(items: widget.attachments, onAdd: widget.panel.isNotEmpty ? _togglePanel : null),
          Padding(
            padding: EdgeInsets.fromLTRB(8, st.flatAgent ? 8 : 7, 10, st.flatAgent ? 8 : 7),
            child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
              _RoundIcon(icon: _voice ? LucideIcons.keyboard300 : LucideIcons.mic300, tooltip: _voice ? pdTr('键盘') : pdTr('语音'), onTap: _toggleVoice),
              Expanded(
                child: _voice
                    ? GestureDetector(
                        onLongPressStart: (_) => _startListen(),
                        onLongPressMoveUpdate: (d) => setState(() => _cancelZone = d.localOffsetFromOrigin.dy < -60),
                        onLongPressEnd: (_) => _endListen(),
                        child: Container(
                          height: st.flatAgent ? 44 : 38,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: _listening ? c.pressed : c.field,
                            borderRadius: BorderRadius.circular(r),
                            border: st.outline > 0 ? Border.all(color: c.divider, width: 0.8) : null,
                          ),
                          child: Text(_listening ? pdTr('松开 结束') : pdTr('按住 说话'), style: TextStyle(fontSize: PdFont.item, fontWeight: FontWeight.w500, color: c.text)),
                        ),
                      )
                    : ConstrainedBox(
                        constraints: BoxConstraints(minHeight: st.flatAgent ? 44 : 38),
                        child: TextField(
                          controller: widget.controller,
                          focusNode: widget.focus,
                          minLines: 1,
                          maxLines: 5,
                          textInputAction: TextInputAction.newline,
                          keyboardType: TextInputType.multiline,
                          style: TextStyle(fontSize: PdFont.item, color: c.text, height: 1.35),
                          contextMenuBuilder: (context, state) => AdaptiveTextSelectionToolbar.buttonItems(
                            anchors: state.contextMenuAnchors,
                            buttonItems: [
                              ...state.contextMenuButtonItems,
                              if (widget.onPasteImage != null)
                                ContextMenuButtonItem(
                                  label: pdTr('粘贴图片'),
                                  onPressed: () {
                                    state.hideToolbar();
                                    widget.onPasteImage!();
                                  },
                                ),
                            ],
                          ),
                          contentInsertionConfiguration: widget.onImageInserted == null
                              ? null
                              : ContentInsertionConfiguration(allowedMimeTypes: const ['image/png', 'image/jpeg', 'image/gif', 'image/webp'], onContentInserted: widget.onImageInserted!),
                          decoration: InputDecoration(
                            hintText: pdTr('输入消息…'),
                            fillColor: c.field,
                            contentPadding: EdgeInsets.symmetric(horizontal: 14, vertical: st.flatAgent ? 11 : 9),
                            border: inputBorder,
                            enabledBorder: inputBorder,
                            focusedBorder: st.outline > 0
                                ? OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(r),
                                    borderSide: BorderSide(color: c.accent, width: 1.0),
                                  )
                                : inputBorder,
                          ),
                        ),
                      ),
              ),
              if (widget.showSlash && !_hasText)
                _SlashButton(
                  onTap: () {
                    widget.controller.text = '/';
                    widget.controller.selection = const TextSelection.collapsed(offset: 1);
                    setState(() => _voice = false);
                    widget.focus.requestFocus();
                  },
                ),
              if (widget.panel.isNotEmpty)
                _RoundIcon(icon: _panel ? LucideIcons.circleX300 : LucideIcons.circlePlus300, tooltip: pdTr('更多'), onTap: _togglePanel),
              if (_hasText && !_voice)
                Padding(
                  padding: const EdgeInsets.only(left: 4, bottom: 2),
                  child: FilledButton(
                    onPressed: widget.onSend,
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(54, 34),
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(r)),
                    ),
                    child: Text(pdTr('发送')),
                  ),
                ),
            ]),
          ),
          AnimatedSize(
            duration: PdMotion.normal,
            curve: PdMotion.curve,
            child: _panel ? _Panel(items: widget.panel, onTap: (k) {
              setState(() => _panel = false);
              widget.onPanel(k);
            }) : const SizedBox(width: double.infinity),
          ),
        ]),
      ),
    );
    if (!_listening) return bar;
    return Stack(clipBehavior: Clip.none, children: [
      bar,
      Positioned(
        left: 40,
        right: 40,
        bottom: 80,
        child: IgnorePointer(
          child: Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(color: _cancelZone ? c.danger : c.accent, borderRadius: BorderRadius.circular(PdSize.cardRadius)),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Icon(_cancelZone ? LucideIcons.x300 : LucideIcons.audioLines300, color: Colors.white, size: 28),
              const SizedBox(height: 8),
              Text(_heard.isEmpty ? pdTr('正在听…') : _heard, textAlign: TextAlign.center, maxLines: 4, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white, fontSize: 14)),
              const SizedBox(height: 6),
              Text(_cancelZone ? pdTr('松开手指，取消') : pdTr('上滑取消'), style: const TextStyle(color: PdDarkUi.overlayText, fontSize: 12)),
            ]),
          ),
        ),
      ),
    ]);
  }
}

/** _RoundIcon：输入栏的圆形图标按钮 */
class _RoundIcon extends StatelessWidget {
  const _RoundIcon({required this.icon, required this.tooltip, required this.onTap});

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Semantics(
        label: tooltip,
        button: true,
        child: InkResponse(
          onTap: onTap,
          radius: 19,
          child: SizedBox(width: 38, height: 38, child: Icon(icon, size: 22, color: context.pd.text2)),
        ),
      );
}

/** _SlashButton：「/」指令按钮 */
class _SlashButton extends StatelessWidget {
  const _SlashButton({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.pd;
    return Semantics(
      label: pdTr('指令'),
      button: true,
      child: InkResponse(
        onTap: onTap,
        radius: 18,
        child: SizedBox(
          width: 34,
          height: 38,
          child: Center(
            child: Container(
              width: 24,
              height: 24,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: c.chip,
                borderRadius: BorderRadius.circular(6),
                border: Border.all(color: c.divider, width: 0.7),
              ),
              child: Text('/', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: c.text2, fontFamily: PdFont.mono, fontFamilyFallback: PdFont.monoFallback)),
            ),
          ),
        ),
      ),
    );
  }
}

/** _QuoteLine：引用回复提示 */
class _QuoteLine extends StatelessWidget {
  const _QuoteLine({required this.text, this.onClear});

  final String text;
  final VoidCallback? onClear;

  @override
  Widget build(BuildContext context) {
    final c = context.pd;
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 6, 12, 0),
      padding: const EdgeInsets.fromLTRB(10, 6, 4, 6),
      decoration: BoxDecoration(
        color: c.chip,
        borderRadius: BorderRadius.circular(context.style.smallRadius),
        border: Border.all(color: c.divider, width: 0.6),
      ),
      child: Row(children: [
        Expanded(child: Text(pdTr('引用：ZX0XZ', [text]), maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: PdFont.time, color: c.text3))),
        GestureDetector(onTap: onClear, child: Padding(padding: const EdgeInsets.all(4), child: Icon(LucideIcons.x300, size: 14, color: c.text3))),
      ]),
    );
  }
}

/** _Attachments：待发送的附件 */
class _Attachments extends StatelessWidget {
  const _Attachments({required this.items, this.onAdd});

  final List<({String name, String status, VoidCallback remove})> items;
  final VoidCallback? onAdd;

  @override
  Widget build(BuildContext context) {
    final c = context.pd;
    final total = items.length + (onAdd != null ? 1 : 0);
    return SizedBox(
      height: 40,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(12, 6, 12, 0),
        itemCount: total,
        separatorBuilder: (_, _) => const SizedBox(width: 6),
        itemBuilder: (_, i) {
          if (i == items.length && onAdd != null) {
            return InkWell(
              onTap: onAdd,
              borderRadius: BorderRadius.circular(context.style.smallRadius + 2),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 10),
                decoration: BoxDecoration(
                  color: c.accent.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(context.style.smallRadius + 2),
                  border: Border.all(color: c.accent.withValues(alpha: 0.3), width: 0.6),
                ),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  Icon(LucideIcons.plus300, size: 14, color: c.accent),
                  const SizedBox(width: 4),
                  Text(pdTr('继续添加'), style: TextStyle(fontSize: PdFont.time, color: c.accent, fontWeight: FontWeight.w500)),
                ]),
              ),
            );
          }
          return Container(
            padding: const EdgeInsets.only(left: 8),
            decoration: BoxDecoration(
              color: c.chip,
              borderRadius: BorderRadius.circular(context.style.smallRadius + 2),
              border: Border.all(color: c.divider, width: 0.6),
            ),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(LucideIcons.paperclip300, size: 14, color: c.text2),
              const SizedBox(width: 4),
              ConstrainedBox(constraints: const BoxConstraints(maxWidth: 140), child: Text(items[i].name, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: PdFont.time, color: c.text2))),
              if (items[i].status.isNotEmpty) Text(' ${items[i].status}', style: TextStyle(fontSize: PdFont.tiny, color: c.text3)),
              GestureDetector(onTap: items[i].remove, child: Padding(padding: const EdgeInsets.all(6), child: Icon(LucideIcons.x300, size: 14, color: c.text3))),
            ]),
          );
        },
      ),
    );
  }
}

/** _Panel：扩展面板（每行 4 个） */
class _Panel extends StatelessWidget {
  const _Panel({required this.items, required this.onTap});

  final List<PanelItem> items;
  final void Function(String key) onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.pd;
    final st = context.style;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 10),
      decoration: BoxDecoration(border: Border(top: BorderSide(color: c.divider, width: PdSize.divider))),
      child: LayoutBuilder(builder: (context, box) {
        final w = (box.maxWidth - 3 * 12) / 4;
        return Wrap(spacing: 12, runSpacing: 14, children: [
          for (final it in items)
            SizedBox(
              width: w,
              child: GestureDetector(
                onTap: () => onTap(it.key),
                behavior: HitTestBehavior.opaque,
                child: Column(children: [
                  Container(
                    width: 52,
                    height: 52,
                    decoration: BoxDecoration(
                      color: c.card,
                      borderRadius: BorderRadius.circular(st.smallRadius + 4),
                      border: Border.all(color: c.divider, width: 0.8),
                    ),
                    child: it.art?.call(c.text2) ?? Icon(it.icon, size: 22, color: c.text2),
                  ),
                  const SizedBox(height: 6),
                  Text(it.label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: PdFont.time, color: c.text3)),
                ]),
              ),
            ),
        ]);
      }),
    );
  }
}
