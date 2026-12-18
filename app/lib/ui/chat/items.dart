/**
 * 聊天项组件：我方与 Agent 气泡（带小三角）、思考过程、工具卡片、审批卡片、改动卡片、系统提示、文件消息。
 */
library;

import '../../l10n/app_locale.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../../data/chat.dart';
import '../../data/models.dart';
import '../agents.dart';
import '../file_kinds.dart';
import '../format.dart';
import '../avatars.dart';
import '../styles.dart';
import '../tokens.dart';
import '../widgets.dart';
import 'markdown.dart';

/** bubbleMax：气泡最大宽度（屏幕宽度的 70%） */
double bubbleMax(BuildContext context) =>
    MediaQuery.sizeOf(context).width * PdSize.bubbleMaxFactor;

/**
 * Bubble：气泡，形状跟随风格（可带指向头像的小三角、渐变底色、粗描边硬阴影，或回复直接铺开不画底色）
 */
class Bubble extends StatelessWidget {
  const Bubble({
    super.key,
    required this.mine,
    required this.child,
    this.color,
  });

  final bool mine;
  final Widget child;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final c = context.pd;
    final st = context.style;
    final flat = !mine && color == null && st.flatAgent;
    final bg = color ?? (mine ? c.bubbleMine : c.bubbleAgent);
    final tail = st.bubbleTail && !flat ? 6.0 : 0.0;
    final gradient = mine && color == null ? st.mineGradient : null;
    final heavy = st.shadow == PdShadowKind.hard;
    // 圆角统一取一个下限，避免不同风格切换后气泡过尖
    final radius = math.max(st.bubbleRadius, 18.0);
    // 靠头像的上角保持直角，另外三个角圆润，形成聊天气泡的方向感
    final radii = BorderRadius.only(
      topLeft: Radius.circular(mine ? radius : 0),
      topRight: Radius.circular(mine ? 0 : radius),
      bottomLeft: Radius.circular(radius),
      bottomRight: Radius.circular(radius),
    );
    final deco = flat
        ? null
        : BoxDecoration(
            color: gradient == null ? bg : null,
            gradient: gradient == null
                ? null
                : LinearGradient(
                    colors: gradient,
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                  ),
            borderRadius: radii,
            border: heavy || (st.outline > 0 && (!mine || st.flatAgent))
                ? Border.all(
                    color: st.outlineColor ?? c.divider,
                    width: heavy ? st.outline : 0.8,
                  )
                : null,
            boxShadow: heavy ? st.shadows : null,
          );
    final box = Container(
      margin: EdgeInsets.only(left: mine ? 0 : tail, right: mine ? tail : 0),
      constraints: flat ? null : BoxConstraints(maxWidth: bubbleMax(context)),
      padding: flat
          ? const EdgeInsets.symmetric(vertical: 2)
          : const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
      decoration: deco,
      width: flat ? double.infinity : null,
      child: child,
    );
    return tail > 0
        ? CustomPaint(painter: _TailPainter(bg, mine), child: box)
        : box;
  }
}

/** _TailPainter：画出指向头像一侧的小三角 */
class _TailPainter extends CustomPainter {
  _TailPainter(this.color, this.mine);

  final Color color;
  final bool mine;

  @override
  void paint(Canvas canvas, Size size) {
    const top = 13.0;
    const w = 6.0;
    const h = 6.0;
    final p = Path();
    if (mine) {
      p.moveTo(size.width - w, top - h);
      p.lineTo(size.width, top);
      p.lineTo(size.width - w, top + h);
    } else {
      p.moveTo(w, top - h);
      p.lineTo(0, top);
      p.lineTo(w, top + h);
    }
    p.close();
    canvas.drawPath(p, Paint()..color = color);
  }

  @override
  bool shouldRepaint(_TailPainter old) =>
      old.color != color || old.mine != mine;
}

/** TimeDivider：时间分隔 */
class TimeDivider extends StatelessWidget {
  const TimeDivider(this.ms, {super.key});

  final int ms;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 6),
    child: Center(
      child: Text(
        formatChatTime(ms),
        style: TextStyle(fontSize: PdFont.tiny, color: context.pd.text4),
      ),
    ),
  );
}

/**
 * _MessageQuickActions：AI 官网风格的轻量操作栏（直接复制 + 原文/渲染切换）
 */
class _MessageQuickActions extends StatefulWidget {
  const _MessageQuickActions({
    required this.text,
    required this.raw,
    required this.onToggleRaw,
    this.onDelete,
    this.alignEnd = false,
  });

  final String text;
  final bool raw;
  final VoidCallback onToggleRaw;
  final VoidCallback? onDelete;
  final bool alignEnd;

  @override
  State<_MessageQuickActions> createState() => _MessageQuickActionsState();
}

class _MessageQuickActionsState extends State<_MessageQuickActions> {
  bool _copied = false;
  Timer? _timer;

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: widget.text));
    if (!mounted) return;
    setState(() => _copied = true);
    _timer?.cancel();
    _timer = Timer(const Duration(milliseconds: 1500), () {
      if (mounted) setState(() => _copied = false);
    });
    toast(context, pdTr('已复制'));
  }

  Widget _btn(
    BuildContext context, {
    required IconData icon,
    required String tooltip,
    required VoidCallback onTap,
    bool active = false,
  }) {
    final c = context.pd;
    return Semantics(
      label: tooltip,
      button: true,
      child: Tooltip(
        message: tooltip,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(8),
          child: SizedBox(
            width: 32,
            height: 30,
            child: Icon(icon, size: 17, color: active ? c.accent : c.text3),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: widget.alignEnd
            ? MainAxisAlignment.end
            : MainAxisAlignment.start,
        children: [
          _btn(
            context,
            icon: _copied ? LucideIcons.check300 : LucideIcons.copy300,
            tooltip: pdTr('复制'),
            active: _copied,
            onTap: _copy,
          ),
          const SizedBox(width: 4),
          _btn(
            context,
            icon: widget.raw ? LucideIcons.eye300 : LucideIcons.code300,
            tooltip: widget.raw ? pdTr('Markdown 渲染') : pdTr('显示原文'),
            active: widget.raw,
            onTap: widget.onToggleRaw,
          ),
          if (widget.onDelete != null) ...[
            const SizedBox(width: 4),
            _btn(
              context,
              icon: LucideIcons.trash2300,
              tooltip: pdTr('删除'),
              onTap: widget.onDelete!,
            ),
          ],
        ],
      ),
    );
  }
}

/**
 * UserBubble：我发出的消息；超长文本默认折叠前 5 行，点按可展开全部；文件传输助手下支持 Markdown 渲染、显示原文与快捷复制
 */
class UserBubble extends StatefulWidget {
  const UserBubble({
    super.key,
    required this.item,
    this.markdown = false,
    this.showActions = false,
    this.onForceQueued,
    this.onEditQueued,
    this.onCancelQueued,
    this.onDelete,
  });

  final UserItem item;
  final bool markdown;
  final bool showActions;
  final VoidCallback? onForceQueued;
  final VoidCallback? onEditQueued;
  final VoidCallback? onCancelQueued;
  final VoidCallback? onDelete;

  @override
  State<UserBubble> createState() => _UserBubbleState();
}

class _UserBubbleState extends State<UserBubble> {
  bool _expanded = false;
  bool _raw = false;

  @override
  Widget build(BuildContext context) {
    final c = context.pd;
    final item = widget.item;
    final text = item.fileName.isNotEmpty && item.text.isEmpty
        ? pdTr('[文字] ZX0XZ', [item.fileName])
        : item.text;
    final isLong = text.length > 280 || text.split('\n').length > 6;
    final body = text.isEmpty
        ? const SizedBox.shrink()
        : (widget.markdown && !_raw
              ? (isLong && !_expanded
                    ? ConstrainedBox(
                        constraints: const BoxConstraints(maxHeight: 160),
                        child: ClipRect(
                          child: SingleChildScrollView(
                            physics: const NeverScrollableScrollPhysics(),
                            child: MdText(text, color: c.bubbleMineText),
                          ),
                        ),
                      )
                    : MdText(text, color: c.bubbleMineText))
              : Text(
                  text,
                  maxLines: isLong && !_expanded ? 5 : null,
                  overflow: isLong && !_expanded ? TextOverflow.ellipsis : null,
                  style: TextStyle(
                    fontSize: PdFont.item,
                    height: 1.5,
                    color: c.bubbleMineText,
                  ),
                ));
    final bubble = Bubble(
      mine: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (text.isNotEmpty) body,
          if (isLong)
            GestureDetector(
              onTap: () => setState(() => _expanded = !_expanded),
              child: Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  _expanded ? pdTr('收起') : pdTr('展开全部'),
                  style: TextStyle(
                    fontSize: PdFont.tiny,
                    fontWeight: FontWeight.w600,
                    color: c.bubbleMineText.withValues(alpha: 0.85),
                  ),
                ),
              ),
            ),
          for (final k in item.skills)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    LucideIcons.sparkles300,
                    size: 14,
                    color: c.bubbleMineText.withValues(alpha: 0.6),
                  ),
                  const SizedBox(width: 4),
                  Flexible(
                    child: Text(
                      k,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: PdFont.summary,
                        color: c.bubbleMineText.withValues(alpha: 0.75),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          for (final a in item.attachments)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    LucideIcons.paperclip300,
                    size: 14,
                    color: c.bubbleMineText.withValues(alpha: 0.6),
                  ),
                  const SizedBox(width: 4),
                  Flexible(
                    child: Text(
                      a.split('/').last,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: PdFont.summary,
                        color: c.bubbleMineText.withValues(alpha: 0.75),
                      ),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
    final queuedCol = Column(
      crossAxisAlignment: CrossAxisAlignment.end,
      mainAxisSize: MainAxisSize.min,
      children: [
        bubble,
        if (widget.showActions && text.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(right: 6),
            child: _MessageQuickActions(
              text: text,
              raw: _raw,
              alignEnd: true,
              onToggleRaw: () => setState(() => _raw = !_raw),
              onDelete: widget.onDelete,
            ),
          ),
        if (item.queued && item.clientId.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 5, right: 2),
            child: Wrap(
              spacing: 6,
              runSpacing: 4,
              alignment: WrapAlignment.end,
              children: [
                if (widget.onForceQueued != null)
                  _queueActionChip(
                    context,
                    icon: LucideIcons.zap300,
                    label: pdTr('强制提交'),
                    color: c.accent,
                    onTap: widget.onForceQueued!,
                  ),
                if (widget.onEditQueued != null)
                  _queueActionChip(
                    context,
                    icon: LucideIcons.pencil300,
                    label: pdTr('编辑'),
                    color: c.text2,
                    onTap: widget.onEditQueued!,
                  ),
                if (widget.onCancelQueued != null)
                  _queueActionChip(
                    context,
                    icon: LucideIcons.undo2300,
                    label: pdTr('撤销'),
                    color: c.danger,
                    onTap: widget.onCancelQueued!,
                  ),
              ],
            ),
          ),
      ],
    );
    return Row(
      mainAxisAlignment: MainAxisAlignment.end,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (item.cancelled)
          Padding(
            padding: const EdgeInsets.only(right: 6, top: 10),
            child: Text(
              pdTr('已撤销'),
              style: TextStyle(fontSize: PdFont.tiny, color: c.text4),
            ),
          )
        else if (item.queued)
          Padding(
            padding: const EdgeInsets.only(right: 6, top: 10),
            child: Text(
              pdTr('排队中'),
              style: TextStyle(fontSize: PdFont.tiny, color: c.accent),
            ),
          ),
        Flexible(
          child: (item.cancelled
              ? Opacity(opacity: 0.55, child: queuedCol)
              : queuedCol),
        ),
        const SizedBox(width: 8),
        const MyAvatar(size: PdSize.chatAvatar),
      ],
    );
  }

  Widget _queueActionChip(
    BuildContext context, {
    required IconData icon,
    required String label,
    required Color color,
    required VoidCallback onTap,
  }) {
    final c = context.pd;
    return Material(
      color: c.card,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: c.divider, width: 0.6),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 12.5, color: color),
              const SizedBox(width: 4),
              Text(
                label,
                style: TextStyle(
                  fontSize: PdFont.tiny,
                  color: color,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/** AgentRow：Agent 一侧的一行（头像 + 内容） */
class AgentRow extends StatelessWidget {
  const AgentRow({
    super.key,
    required this.kind,
    required this.child,
    this.showAvatar = true,
    this.avatar,
  });

  final String kind;
  final Widget child;
  final bool showAvatar;

  /** 替换默认的 Agent 头像（模板会话显示模板头像） */
  final Widget? avatar;

  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      SizedBox(
        width: PdSize.chatAvatar,
        child: showAvatar
            ? (avatar ?? AgentAvatar(kind, size: PdSize.chatAvatar))
            : null,
      ),
      const SizedBox(width: 8),
      Flexible(
        child: Align(alignment: Alignment.centerLeft, child: child),
      ),
    ],
  );
}

/**
 * TypingDots：三点脉冲加载动画（等待首个响应块或过渡阶段展示）
 */
class TypingDots extends StatefulWidget {
  const TypingDots({super.key, this.color});

  final Color? color;

  @override
  State<TypingDots> createState() => _TypingDotsState();
}

class _TypingDotsState extends State<TypingDots>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1100),
  )..repeat();

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final color = widget.color ?? context.pd.accent;
    return AnimatedBuilder(
      animation: _ctrl,
      builder: (_, _) => Row(
        mainAxisSize: MainAxisSize.min,
        children: List.generate(3, (i) {
          final phase = (_ctrl.value - i * 0.18) % 1.0;
          final wave = phase < 0.5 ? math.sin(phase * math.pi * 2) : 0.0;
          final scale = 0.72 + 0.35 * wave;
          final alpha = 0.32 + 0.68 * wave;
          return Container(
            margin: EdgeInsets.only(right: i == 2 ? 0 : 4),
            width: 6,
            height: 6,
            transformAlignment: Alignment.center,
            transform: Matrix4.diagonal3Values(scale, scale, 1),
            decoration: BoxDecoration(
              color: color.withValues(alpha: alpha),
              shape: BoxShape.circle,
            ),
          );
        }),
      ),
    );
  }
}

/**
 * WaitingBubble：收到第一个片段之前的等待提示气泡
 */
class WaitingBubble extends StatelessWidget {
  const WaitingBubble({super.key, required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final c = context.pd;
    return Bubble(
      mine: false,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          TypingDots(color: c.accent),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              label,
              style: TextStyle(fontSize: PdFont.summary, color: c.text2),
            ),
          ),
        ],
      ),
    );
  }
}

/**
 * AgentBubble：Agent 回复（Markdown），流式输出时末尾显示光标；文件传输助手下支持原文切换与直接复制
 */
class AgentBubble extends StatefulWidget {
  const AgentBubble({super.key, required this.item, this.showActions = false, this.onDelete});

  final AgentItem item;
  final bool showActions;
  final VoidCallback? onDelete;

  @override
  State<AgentBubble> createState() => _AgentBubbleState();
}

class _AgentBubbleState extends State<AgentBubble> {
  bool _raw = false;

  @override
  Widget build(BuildContext context) {
    final c = context.pd;
    final item = widget.item;
    final bubble = Bubble(
      mine: false,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (item.text.isEmpty && item.streaming)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 4),
              child: TypingDots(),
            )
          else if (_raw)
            SelectableText(
              item.text,
              style: TextStyle(
                fontSize: PdFont.item,
                height: 1.5,
                color: c.text,
              ),
            )
          else
            MdText(item.text + (item.streaming ? ' ▍' : '')),
        ],
      ),
    );
    if (!widget.showActions || item.streaming || item.text.isEmpty)
      return bubble;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        bubble,
        Padding(
          padding: const EdgeInsets.only(left: 6),
          child: _MessageQuickActions(
            text: item.text,
            raw: _raw,
            onToggleRaw: () => setState(() => _raw = !_raw),
            onDelete: widget.onDelete,
          ),
        ),
      ],
    );
  }
}

/**
 * ThinkingBlock：思考过程，默认折叠
 */
class ThinkingBlock extends StatefulWidget {
  const ThinkingBlock({super.key, required this.item});

  final ThinkingItem item;

  @override
  State<ThinkingBlock> createState() => _ThinkingBlockState();
}

class _ThinkingBlockState extends State<ThinkingBlock> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final c = context.pd;
    final st = context.style;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final thinkTextColor = dark
        ? Color.lerp(c.text3, c.page, 0.08)!
        : c.text3;
    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: bubbleMax(context) + 10),
      child: GestureDetector(
        onTap: () => setState(() => _open = !_open),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
          decoration: BoxDecoration(
            color: dark ? Color.lerp(c.tool, c.page, 0.2)! : c.tool,
            borderRadius: BorderRadius.circular(st.smallRadius),
            border: st.outline > 0
                ? Border.all(color: c.divider, width: 0.8)
                : null,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Icon(LucideIcons.brain300, size: 14, color: thinkTextColor),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      widget.item.done ? pdTr('思考过程') : pdTr('正在思考…'),
                      style: TextStyle(
                        fontSize: PdFont.summary,
                        color: thinkTextColor,
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                  Icon(
                    _open
                        ? LucideIcons.chevronUp300
                        : LucideIcons.chevronDown300,
                    size: 14,
                    color: thinkTextColor,
                  ),
                ],
              ),
              if (_open)
                Container(
                  margin: const EdgeInsets.only(top: 6),
                  padding: const EdgeInsets.only(left: 8),
                  decoration: BoxDecoration(
                    border: Border(
                      left: BorderSide(
                        color: c.accent.withValues(alpha: dark ? 0.35 : 0.45),
                        width: 1.5,
                      ),
                    ),
                  ),
                  child: Text(
                    widget.item.text,
                    style: TextStyle(
                      fontSize: PdFont.summary,
                      height: 1.5,
                      color: thinkTextColor,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/** toolIcon：工具类型图标（电脑端统一为 command、read、edit、search、web、other） */
IconData toolIcon(String kind) => switch (kind) {
  'command' || 'exec' || 'bash' || 'shell' => LucideIcons.squareTerminal300,
  'read' => LucideIcons.fileText300,
  'write' || 'edit' => LucideIcons.filePen300,
  'search' || 'grep' || 'glob' => LucideIcons.search300,
  'web' || 'fetch' => LucideIcons.globe300,
  'task' || 'agent' => LucideIcons.bot300,
  'todo' => LucideIcons.listTodo300,
  _ => LucideIcons.wrench300,
};

/** _prettyInput：工具参数的可读文本 */
String _prettyInput(Map<String, dynamic> input) {
  if (input.isEmpty) return '';
  final cmd = input['command'];
  if (cmd is String && input.length <= 2) return cmd;
  return const JsonEncoder.withIndent('  ').convert(input);
}

String toolKindLabel(String kind) => switch (kind) {
  'command' || 'exec' || 'bash' || 'shell' => pdTr('命令'),
  'read' => pdTr('读取'),
  'write' => pdTr('写入'),
  'edit' => pdTr('编辑'),
  'search' || 'grep' || 'glob' => pdTr('搜索'),
  'web' || 'fetch' => pdTr('网页'),
  _ => '',
};

/**
 * WorkGroupCard：连续多个思考/工具调用的时间线分组卡片（参照 t3code / paseo 设计）
 */
class WorkGroupCard extends StatefulWidget {
  const WorkGroupCard({super.key, required this.steps, this.live = false});

  final List<ChatItem> steps;

  /** live：当前会话仍在执行，且这组是最新一组步骤；否则按“已完成”展示 */
  final bool live;

  @override
  State<WorkGroupCard> createState() => _WorkGroupCardState();
}

class _WorkGroupCardState extends State<WorkGroupCard> {
  bool? _manual;

  bool get _active =>
      widget.live &&
      widget.steps.any(
        (s) => (s is ThinkingItem && !s.done) || (s is ToolItem && !s.done),
      );
  bool get _hasErr => widget.steps.any((s) => s is ToolItem && s.isError);

  @override
  Widget build(BuildContext context) {
    final c = context.pd;
    // 默认折叠，用户点标题栏再展开；执行中也保持紧凑
    final open = _manual ?? false;
    final thinkCount = widget.steps.whereType<ThinkingItem>().length;
    final toolCount = widget.steps.whereType<ToolItem>().length;
    final parts = <String>[
      if (thinkCount > 0) '${pdTr('思考')} $thinkCount',
      if (toolCount > 0) '${pdTr('工具')} $toolCount',
    ];
    final activeTool = widget.steps
        .whereType<ToolItem>()
        .where((t) => !t.done)
        .lastOrNull;
    final summary = _active
        ? '${pdTr('正在执行 · ')}${activeTool?.summary ?? '${widget.steps.length} ${pdTr('步')}'}'
        : (_hasErr
              ? pdTr('执行步骤中存在异常（共 ZX0XZ 步）', [widget.steps.length])
              : '${pdTr('已完成')} ${widget.steps.length} ${pdTr('个步骤')}（${parts.join(' · ')}）');
    final headColor = _active ? c.accent : (_hasErr ? c.danger : c.text2);

    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: bubbleMax(context) + 12),
      child: Container(
        decoration: BoxDecoration(
          color: c.tool,
          borderRadius: BorderRadius.circular(context.style.smallRadius),
          border: Border.all(
            color: _hasErr ? c.danger.withValues(alpha: 0.45) : c.divider,
            width: 0.8,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            InkWell(
              onTap: () => setState(() => _manual = !open),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 11,
                  vertical: 8,
                ),
                child: Row(
                  children: [
                    if (_active)
                      SizedBox(
                        width: 13,
                        height: 13,
                        child: CircularProgressIndicator(
                          strokeWidth: 1.5,
                          color: c.accent,
                        ),
                      )
                    else
                      Icon(
                        _hasErr
                            ? LucideIcons.circleAlert300
                            : LucideIcons.listChecks300,
                        size: 15,
                        color: headColor,
                      ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        summary,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: PdFont.summary,
                          fontWeight: FontWeight.w500,
                          color: headColor,
                        ),
                      ),
                    ),
                    Icon(
                      open
                          ? LucideIcons.chevronUp300
                          : LucideIcons.chevronDown300,
                      size: 15,
                      color: c.text3,
                    ),
                  ],
                ),
              ),
            ),
            if (open) ...[
              Container(height: PdSize.divider, color: c.divider),
              Padding(
                padding: const EdgeInsets.fromLTRB(10, 8, 8, 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (var i = 0; i < widget.steps.length; i++)
                      Padding(
                        padding: EdgeInsets.only(
                          bottom: i == widget.steps.length - 1 ? 0 : 6,
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Padding(
                              padding: const EdgeInsets.only(top: 10, right: 8),
                              child: Container(
                                width: 6,
                                height: 6,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color:
                                      ((widget.steps[i] is ThinkingItem &&
                                              !(widget.steps[i] as ThinkingItem)
                                                  .done) ||
                                          (widget.steps[i] is ToolItem &&
                                              !(widget.steps[i] as ToolItem)
                                                  .done))
                                      ? c.accent
                                      : ((widget.steps[i] is ToolItem &&
                                                (widget.steps[i] as ToolItem)
                                                    .isError)
                                            ? c.danger
                                            : c.text3),
                                ),
                              ),
                            ),
                            Expanded(
                              child: switch (widget.steps[i]) {
                                final ThinkingItem th => ThinkingBlock(
                                  item: th,
                                ),
                                final ToolItem tl => ToolCard(item: tl),
                                _ => const SizedBox.shrink(),
                              },
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/**
 * ToolCard：工具调用卡片，默认折叠，展开看参数与输出
 */
class ToolCard extends StatefulWidget {
  const ToolCard({super.key, required this.item});

  final ToolItem item;

  @override
  State<ToolCard> createState() => _ToolCardState();
}

class _ToolCardState extends State<ToolCard> {
  bool _open = false;
  bool _full = false;

  @override
  Widget build(BuildContext context) {
    final c = context.pd;
    final t = widget.item;
    final mono = TextStyle(
      fontSize: 12,
      height: 1.45,
      color: c.text2,
      fontFamily: PdFont.mono,
      fontFamilyFallback: PdFont.monoFallback,
    );
    final input = _prettyInput(t.input);
    // 输出较长时先显示前 20 行（最多 2000 字）
    var output = t.output;
    final head = output.split('\n').take(20).join('\n');
    final short = head.length > 2000 ? head.substring(0, 2000) : head;
    final long = short.length < output.length;
    if (long && !_full) output = '$short\n…';
    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: bubbleMax(context) + 10),
      child: Container(
        decoration: BoxDecoration(
          color: c.tool,
          borderRadius: BorderRadius.circular(context.style.smallRadius),
          border: Border.all(
            color: t.isError ? c.danger.withValues(alpha: 0.45) : c.divider,
            width: 0.8,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: () => setState(() => _open = !_open),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Icon(
                        toolIcon(t.kind),
                        size: 15,
                        color: t.isError ? c.danger : c.text2,
                      ),
                      if (toolKindLabel(t.kind).isNotEmpty) ...[
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 5,
                            vertical: 1,
                          ),
                          decoration: BoxDecoration(
                            color: c.page.withValues(alpha: 0.7),
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: Text(
                            toolKindLabel(t.kind),
                            style: TextStyle(fontSize: 10.5, color: c.text3),
                          ),
                        ),
                      ],
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          t.summary,
                          maxLines: _open ? 4 : 1,
                          overflow: TextOverflow.ellipsis,
                          style: mono.copyWith(
                            color: t.isError ? c.danger : c.text2,
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      if (!t.done)
                        SizedBox(
                          width: 12,
                          height: 12,
                          child: CircularProgressIndicator(
                            strokeWidth: 1.5,
                            color: c.text3,
                          ),
                        )
                      else
                        Icon(
                          t.isError
                              ? LucideIcons.circleX300
                              : (_open
                                    ? LucideIcons.chevronDown300
                                    : LucideIcons.chevronRight300),
                          size: 15,
                          color: t.isError ? c.danger : c.text4,
                        ),
                    ],
                  ),
                  if (_open) ...[
                    if (input.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Container(height: PdSize.divider, color: c.divider),
                      const SizedBox(height: 6),
                      Text(
                        pdTr('参数'),
                        style: TextStyle(
                          fontSize: PdFont.tiny,
                          fontWeight: FontWeight.w600,
                          color: c.text3,
                        ),
                      ),
                      const SizedBox(height: 2),
                      SelectableText(input, style: mono),
                    ],
                    if (t.output.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Container(height: PdSize.divider, color: c.divider),
                      const SizedBox(height: 6),
                      Text(
                        pdTr('输出'),
                        style: TextStyle(
                          fontSize: PdFont.tiny,
                          fontWeight: FontWeight.w600,
                          color: c.text3,
                        ),
                      ),
                      const SizedBox(height: 2),
                      SelectableText(pdTr(output), style: mono),
                      if (long)
                        GestureDetector(
                          onTap: () => setState(() => _full = !_full),
                          child: Padding(
                            padding: const EdgeInsets.only(top: 4),
                            child: Text(
                              _full ? pdTr('收起') : pdTr('展开全部'),
                              style: TextStyle(
                                fontSize: PdFont.time,
                                color: c.accent,
                              ),
                            ),
                          ),
                        ),
                    ],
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

/** approvalTitle：审批标题 */
String approvalTitle(String kind) => switch (kind) {
  'command' || 'exec' || 'bash' || 'shell' => pdTr('需要执行命令'),
  'write' || 'edit' => pdTr('需要修改文件'),
  'read' => pdTr('需要读取文件'),
  'web' || 'fetch' => pdTr('需要访问网络'),
  _ => pdTr('需要你的确认'),
};

/**
 * ApprovalCard：审批卡片（允许、拒绝、本会话总是允许此类操作）
 */
class ApprovalCard extends StatelessWidget {
  const ApprovalCard({super.key, required this.item, required this.onDecide});

  final ApprovalItem item;
  final void Function(String action) onDecide;

  @override
  Widget build(BuildContext context) {
    final c = context.pd;
    final st = context.style;
    final pending = item.status == ApprovalStatus.pending;
    final detail = _prettyInput(item.input).isNotEmpty
        ? _prettyInput(item.input)
        : item.summary;
    final result = switch (item.status) {
      ApprovalStatus.allowed =>
        item.always ? pdTr('已允许（本会话总是允许此类操作）') : pdTr('已允许'),
      ApprovalStatus.denied => pdTr('已拒绝'),
      ApprovalStatus.expired => pdTr('超过 10 分钟未处理，已按拒绝处理'),
      _ => '',
    };
    final radius = st.cardRadius.clamp(2.0, 12.0);
    return Container(
      width: math.min(bubbleMax(context) + 10, 312),
      decoration: BoxDecoration(
        color: c.card,
        border: Border.all(color: c.warnBorder, width: 1.0),
        borderRadius: BorderRadius.circular(radius),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: c.warnBg,
              border: Border(
                bottom: BorderSide(
                  color: c.warnBorder.withValues(alpha: 0.6),
                  width: 0.6,
                ),
              ),
            ),
            child: Row(
              children: [
                Icon(LucideIcons.shieldAlert300, size: 15, color: c.warnText),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    approvalTitle(item.kind),
                    style: TextStyle(
                      fontSize: PdFont.summary,
                      fontWeight: FontWeight.w600,
                      color: c.warnText,
                    ),
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 1,
                  ),
                  decoration: BoxDecoration(
                    color: c.card.withValues(alpha: 0.7),
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: Text(
                    item.tool,
                    style: TextStyle(
                      fontSize: PdFont.tiny,
                      color: c.warnText,
                      fontFamily: PdFont.mono,
                      fontFamilyFallback: PdFont.monoFallback,
                    ),
                  ),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 8,
                  ),
                  constraints: const BoxConstraints(maxHeight: 180),
                  decoration: BoxDecoration(
                    color: c.tool,
                    borderRadius: BorderRadius.circular(st.smallRadius),
                    border: Border.all(color: c.divider, width: 0.8),
                  ),
                  child: SingleChildScrollView(
                    child: SelectableText(
                      detail,
                      style: TextStyle(
                        fontSize: 12,
                        height: 1.45,
                        color: c.text,
                        fontFamily: PdFont.mono,
                        fontFamilyFallback: PdFont.monoFallback,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                if (pending) ...[
                  Row(
                    children: [
                      Expanded(
                        child: FilledButton(
                          onPressed: () => onDecide('allow'),
                          style: FilledButton.styleFrom(
                            minimumSize: const Size(0, 36),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(
                                st.smallRadius,
                              ),
                            ),
                          ),
                          child: Text(pdTr('允许')),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: OutlinedButton(
                          onPressed: () => onDecide('deny'),
                          style: OutlinedButton.styleFrom(
                            minimumSize: const Size(0, 36),
                            foregroundColor: c.text2,
                            backgroundColor: c.card,
                            side: BorderSide(color: c.divider, width: 0.9),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(
                                st.smallRadius,
                              ),
                            ),
                          ),
                          child: Text(pdTr('拒绝')),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 2),
                  TextButton(
                    onPressed: () => onDecide('always'),
                    style: TextButton.styleFrom(
                      foregroundColor: c.text3,
                      minimumSize: const Size(0, 30),
                      padding: const EdgeInsets.symmetric(vertical: 4),
                    ),
                    child: Text(
                      pdTr('本会话总是允许此类操作'),
                      style: TextStyle(fontSize: PdFont.time),
                    ),
                  ),
                ] else
                  Text(
                    result,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: PdFont.time,
                      color: item.status == ApprovalStatus.allowed
                          ? c.accent
                          : c.text3,
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/**
 * DiffCard：本轮改动卡片
 */
class DiffCard extends StatelessWidget {
  const DiffCard({super.key, required this.item, required this.onOpen});

  final DiffItem item;
  final void Function(FileChange? file) onOpen;

  @override
  Widget build(BuildContext context) {
    final c = context.pd;
    final st = context.style;
    final mono = TextStyle(
      fontSize: 12,
      color: c.text,
      fontFamily: PdFont.mono,
      fontFamilyFallback: PdFont.monoFallback,
    );
    final shown = item.files.take(8).toList();
    return Container(
      width: math.min(bubbleMax(context) + 10, 312),
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(st.cardRadius.clamp(2.0, 12.0)),
        border: Border.all(color: st.outlineColor ?? c.divider, width: 0.8),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
            child: Row(
              children: [
                Icon(LucideIcons.gitCompare300, size: 15, color: c.text2),
                const SizedBox(width: 6),
                Text(
                  pdTr('本轮改动 · ZX0XZ 个文件', [item.files.length]),
                  style: TextStyle(
                    fontSize: PdFont.summary,
                    fontWeight: FontWeight.w600,
                    color: c.text,
                  ),
                ),
              ],
            ),
          ),
          Container(height: PdSize.divider, color: c.divider),
          const SizedBox(height: 4),
          for (final f in shown)
            InkWell(
              onTap: () => onOpen(f),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 5,
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        f.path,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: mono,
                      ),
                    ),
                    const SizedBox(width: 8),
                    ..._stat(c, f),
                  ],
                ),
              ),
            ),
          if (item.files.length > shown.length)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 3),
              child: Text(
                pdTr('还有 ZX0XZ 个文件', [item.files.length - shown.length]),
                style: TextStyle(fontSize: PdFont.time, color: c.text3),
              ),
            ),
          Container(
            height: PdSize.divider,
            margin: const EdgeInsets.only(top: 4),
            color: c.divider,
          ),
          InkWell(
            onTap: () => onOpen(null),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 9, 12, 10),
              child: Row(
                children: [
                  Text(
                    pdTr('查看差异'),
                    style: TextStyle(
                      fontSize: PdFont.summary,
                      fontWeight: FontWeight.w500,
                      color: c.accent,
                    ),
                  ),
                  const SizedBox(width: 2),
                  Icon(LucideIcons.chevronRight300, size: 14, color: c.accent),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  /** _stat：增删行数或状态 */
  static List<Widget> _stat(PdColors c, FileChange f) {
    const s = TextStyle(fontSize: 12);
    if (f.binary) {
      final what = f.status == 'A' || f.status == 'added'
          ? pdTr('新建')
          : (f.status == 'D' || f.status == 'deleted'
                ? pdTr('删除')
                : pdTr('已修改'));
      return [
        Text(pdTr('ZX0XZ · 二进制', [what]), style: s.copyWith(color: c.text3)),
      ];
    }
    if (f.status == 'A' || f.status == 'added')
      return [
        Text(pdTr('+ZX0XZ 新建', [f.added]), style: s.copyWith(color: c.accent)),
      ];
    if (f.status == 'D' || f.status == 'deleted')
      return [Text(pdTr('删除'), style: s.copyWith(color: c.danger))];
    return [
      Text('+${f.added}', style: s.copyWith(color: c.accent)),
      const SizedBox(width: 4),
      Text('-${f.removed}', style: s.copyWith(color: c.danger)),
    ];
  }
}

/**
 * SystemNote：系统提示（灰色居中），出错时红色并可重试
 */
class SystemNote extends StatelessWidget {
  const SystemNote({super.key, required this.item, this.onRetry});

  final SystemItem item;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final c = context.pd;
    final st = context.style;
    return Center(
      child: Container(
        margin: const EdgeInsets.symmetric(horizontal: 32),
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
        decoration: BoxDecoration(
          color: item.error ? c.danger.withValues(alpha: 0.08) : c.tool,
          borderRadius: BorderRadius.circular(st.smallRadius),
          border: Border.all(
            color: item.error ? c.danger.withValues(alpha: 0.25) : c.divider,
            width: 0.6,
          ),
        ),
        child: Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          alignment: WrapAlignment.center,
          children: [
            if (item.error)
              Padding(
                padding: const EdgeInsets.only(right: 5),
                child: Icon(
                  LucideIcons.circleAlert300,
                  size: 13,
                  color: c.danger,
                ),
              ),
            Text(
              pdError(item.text),
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: PdFont.time,
                color: item.error ? c.danger : c.text3,
              ),
            ),
            if (item.error && item.retryable && onRetry != null)
              GestureDetector(
                onTap: onRetry,
                child: Padding(
                  padding: const EdgeInsets.only(left: 8),
                  child: Text(
                    pdTr('重试'),
                    style: TextStyle(
                      fontSize: PdFont.time,
                      fontWeight: FontWeight.w500,
                      color: c.accent,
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

/**
 * FileBubble：文件消息
 */
class FileBubble extends StatelessWidget {
  const FileBubble({
    super.key,
    required this.item,
    required this.status,
    this.onTap,
  });

  final FileItem item;
  final String status;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.pd;
    final st = context.style;
    final card = Container(
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(st.smallRadius + 2),
        border: Border.all(color: c.divider, width: 0.8),
      ),
      clipBehavior: Clip.antiAlias,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          child: Container(
            width: math.min(bubbleMax(context), 240),
            padding: const EdgeInsets.all(12),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        item.name,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: PdFont.item, color: c.text),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        [
                          formatSize(item.size),
                          status,
                        ].where((s) => s.isNotEmpty).join(' · '),
                        style: TextStyle(fontSize: PdFont.time, color: c.text3),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 10),
                FileIcon(name: item.name, isDir: false, size: 40),
              ],
            ),
          ),
        ),
      ),
    );
    return item.up
        ? Row(mainAxisAlignment: MainAxisAlignment.end, children: [card])
        : card;
  }
}

/**
 * ImageBubble：图片消息直接显示缩略图，点击查看大图；取不到图片时退回文件卡片
 */
class ImageBubble extends StatelessWidget {
  const ImageBubble({
    super.key,
    required this.image,
    required this.fallback,
    this.onTap,
  });

  /** image：图片在手机上的文件（取不到时为空） */
  final Future<File?> image;
  final Widget fallback;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.pd;
    return FutureBuilder<File?>(
      future: image,
      builder: (context, snap) {
        if (snap.connectionState != ConnectionState.done) {
          return Container(
            width: 140,
            height: 140,
            decoration: BoxDecoration(
              color: c.card,
              borderRadius: BorderRadius.circular(PdSize.bubbleRadius),
            ),
          );
        }
        final f = snap.data;
        if (f == null) return fallback;
        return GestureDetector(
          onTap: onTap,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(PdSize.bubbleRadius),
            child: ConstrainedBox(
              constraints: const BoxConstraints(
                maxWidth: 200,
                maxHeight: 220,
                minWidth: 60,
                minHeight: 40,
              ),
              child: Image.file(
                f,
                fit: BoxFit.cover,
                cacheWidth: 480,
                errorBuilder: (_, _, _) => fallback,
              ),
            ),
          ),
        );
      },
    );
  }
}

/** SvgBubble：SVG 文件消息直接显示矢量缩略图，点击进入可缩放查看 */
class SvgBubble extends StatelessWidget {
  const SvgBubble({
    super.key,
    required this.image,
    required this.fallback,
    this.onTap,
  });

  final Future<File?> image;
  final Widget fallback;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.pd;
    return FutureBuilder<File?>(
      future: image,
      builder: (context, snap) {
        if (snap.connectionState != ConnectionState.done) {
          return Container(
            width: 140,
            height: 140,
            decoration: BoxDecoration(
              color: c.card,
              borderRadius: BorderRadius.circular(PdSize.bubbleRadius),
            ),
          );
        }
        final f = snap.data;
        if (f == null) return fallback;
        String raw;
        try {
          raw = f.readAsStringSync();
        } catch (_) {
          return fallback;
        }
        final browser = RegExp(
          r'<(filter|foreignObject|marker|style)\b',
          caseSensitive: false,
        ).hasMatch(raw);
        return GestureDetector(
          onTap: onTap,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(PdSize.bubbleRadius),
            child: Container(
              constraints: const BoxConstraints(
                maxWidth: 220,
                maxHeight: 240,
                minWidth: 72,
                minHeight: 48,
              ),
              color: Colors.white,
              padding: const EdgeInsets.all(8),
              child: browser
                  ? SizedBox(
                      width: 200,
                      height: 180,
                      child: _SvgWebPreview(raw: raw),
                    )
                  : SvgPicture.string(
                      raw,
                      fit: BoxFit.contain,
                      errorBuilder: (_, _, _) => fallback,
                    ),
            ),
          ),
        );
      },
    );
  }
}

/** _SvgWebPreview：复杂 SVG 用系统浏览器内核渲染，保留滤镜、渐变和标记 */
class _SvgWebPreview extends StatefulWidget {
  const _SvgWebPreview({required this.raw});

  final String raw;

  @override
  State<_SvgWebPreview> createState() => _SvgWebPreviewState();
}

class _SvgWebPreviewState extends State<_SvgWebPreview> {
  late final WebViewController _controller = WebViewController()
    ..setJavaScriptMode(JavaScriptMode.disabled)
    ..setBackgroundColor(Colors.white)
    ..loadHtmlString(_document(widget.raw));

  static String _document(String raw) =>
      '<!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><style>html,body{margin:0;width:100%;height:100%;background:#fff;overflow:hidden}svg{width:100%;height:100%;display:block}</style></head><body>$raw</body></html>';

  @override
  Widget build(BuildContext context) =>
      IgnorePointer(child: WebViewWidget(controller: _controller));
}
