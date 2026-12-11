/**
 * 通用组件：顶栏、设置行与分组、角标、提示、确认框、底部操作菜单、输入框、空状态。
 */
library;

import 'dart:async';
import 'dart:math' as math;

import '../l10n/app_locale.dart';

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'styles.dart';
import 'tokens.dart';

/**
 * PdBar：顶栏，标题下方可带一行小字
 */
class PdBar extends StatelessWidget implements PreferredSizeWidget {
  const PdBar({
    super.key,
    required this.title,
    this.subtitle = '',
    this.actions = const [],
    this.leading,
    this.dark = false,
    this.onTitleTap,
  });

  final String title;
  final String subtitle;
  final List<Widget> actions;
  final Widget? leading;
  final bool dark;
  final VoidCallback? onTitleTap;

  @override
  Size get preferredSize =>
      Size.fromHeight(subtitle.isEmpty ? PdSize.topBar : PdSize.chatBar);

  @override
  Widget build(BuildContext context) {
    final c = context.pd;
    final st = context.style;
    final route = ModalRoute.of(context);
    // 只让当前非首页显示返回按钮，页面关闭动画开始后立即收起，避免首页残留
    final canPop = route != null && route.isCurrent && !route.isFirst;
    final side = actions.length > 1 ? 44.0 * actions.length + 4 : 56.0;
    // 有背景装饰的风格里顶栏半透明，让光斑透出来；硬阴影风格用粗线收边
    final glass =
        st.backdrop != PdBackdropKind.none &&
        st.backdrop != PdBackdropKind.dots;
    final bg = dark
        ? c.termBar
        : (glass ? c.topBar.withValues(alpha: 0.55) : c.topBar);
    final fg = dark ? Colors.white : _barForeground(bg, c.onBar);
    final lead =
        leading ??
        (canPop
            ? PdIconButton(
                icon: LucideIcons.chevronLeft300,
                color: fg,
                tooltip: pdTr('返回'),
                onTap: () => Navigator.of(context).maybePop(),
              )
            : null);
    final lineColor = dark
        ? c.termKey
        : (st.shadow == PdShadowKind.hard
              ? (st.outlineColor ?? c.divider)
              : (glass ? Colors.transparent : c.divider));
    final lineWidth = st.shadow == PdShadowKind.hard && !dark
        ? st.outline
        : PdSize.divider;
    final left = (st.titleLeft && !dark) || actions.length >= 3;
    final titleStyle = TextStyle(
      fontSize: subtitle.isEmpty ? PdFont.title : PdFont.listTitle,
      fontWeight: st.titleWeight,
      color: fg,
      fontFamily: dark ? null : st.titleFont?.first,
      fontFamilyFallback: dark ? null : st.titleFont,
    );
    final titleBox = GestureDetector(
      onTap: onTitleTap,
      behavior: HitTestBehavior.opaque,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: left
            ? CrossAxisAlignment.start
            : CrossAxisAlignment.center,
        children: [
          Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: titleStyle,
          ),
          if (subtitle.isNotEmpty)
            Text(
              subtitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: PdFont.tiny,
                color: dark ? PdDarkUi.subtle : fg.withValues(alpha: 0.6),
              ),
            ),
        ],
      ),
    );
    return Material(
      color: bg,
      child: SafeArea(
        bottom: false,
        child: Container(
          height: preferredSize.height,
          decoration: BoxDecoration(
            border: Border(
              bottom: BorderSide(color: lineColor, width: lineWidth),
            ),
          ),
          child: Row(
            children: [
              if (left && lead == null)
                const SizedBox(width: PdSize.gutter)
              else
                SizedBox(
                  width: left ? 44 : side,
                  child: lead == null
                      ? null
                      : Align(alignment: Alignment.centerLeft, child: lead),
                ),
              Expanded(child: titleBox),
              SizedBox(
                width: left ? null : side,
                child: Row(
                  mainAxisSize: left ? MainAxisSize.min : MainAxisSize.max,
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: actions,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/** _barForeground：顶栏字色与原配色对比不足时，自动换成可读的前景颜色 */
Color _barForeground(Color bg, Color preferred) {
  final a = bg.computeLuminance();
  final b = preferred.computeLuminance();
  final ratio = (math.max(a, b) + 0.05) / (math.min(a, b) + 0.05);
  if (ratio >= 3) return preferred;
  return a > 0.45 ? Colors.black : Colors.white;
}

/** PdIconButton：44×44 可点击图标 */
class PdIconButton extends StatelessWidget {
  const PdIconButton({
    super.key,
    required this.icon,
    required this.onTap,
    this.tooltip = '',
    this.color,
    this.size = 22,
  });

  final IconData icon;
  final VoidCallback? onTap;
  final String tooltip;
  final Color? color;
  final double size;

  @override
  Widget build(BuildContext context) {
    final btn = InkResponse(
      onTap: onTap,
      radius: 22,
      child: SizedBox(
        width: PdSize.touch,
        height: PdSize.touch,
        child: Icon(
          icon,
          size: size,
          color: onTap == null ? context.pd.text4 : (color ?? context.pd.text),
        ),
      ),
    );
    return tooltip.isEmpty
        ? btn
        : Semantics(label: tooltip, button: true, child: btn);
  }
}

/** InsetDivider：左侧缩进的分割线 */
class InsetDivider extends StatelessWidget {
  const InsetDivider({super.key, this.indent = PdSize.gutter, this.color});

  final double indent;
  final Color? color;

  @override
  Widget build(BuildContext context) => Container(
    color:
        color ?? (context.style.inset ? Colors.transparent : context.pd.card),
    padding: EdgeInsets.only(left: indent),
    child: Container(height: PdSize.divider, color: context.pd.divider),
  );
}

/**
 * PdCell：设置行（图标、标题、右侧说明、箭头或开关）
 */
class PdCell extends StatelessWidget {
  const PdCell({
    super.key,
    required this.title,
    this.icon,
    this.value = '',
    this.onTap,
    this.trailing,
    this.danger = false,
    this.subtitle = '',
    this.arrow = true,
    this.tint,
    this.leadingAvatar,
  });

  final String title;
  final IconData? icon;
  final String value;
  final String subtitle;
  final VoidCallback? onTap;
  final Widget? trailing;
  final bool danger;
  final bool arrow;

  /** 图标底色：设置后图标放在同色小方块里（用于发现页等入口） */
  final Color? tint;

  /** 行首头像（用于通讯录），设置后不再显示图标 */
  final Widget? leadingAvatar;

  @override
  Widget build(BuildContext context) {
    final c = context.pd;
    final st = context.style;
    return Material(
      color: st.inset ? Colors.transparent : c.card,
      child: InkWell(
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: PdSize.settingItem),
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: PdSize.gutter,
              vertical: 8,
            ),
            child: Row(
              children: [
                if (leadingAvatar != null) ...[
                  leadingAvatar!,
                  const SizedBox(width: 12),
                ] else if (icon != null && tint != null && !st.monoIcons) ...[
                  Builder(
                    builder: (_) {
                      final base = tint!;
                      return Container(
                        width: 30,
                        height: 30,
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                            colors: [
                              Color.lerp(base, Colors.white, 0.24)!,
                              base,
                              Color.lerp(base, Colors.black, 0.18)!,
                            ],
                          ),
                          border: Border.all(
                            color: Colors.white.withValues(alpha: 0.18),
                            width: 0.7,
                          ),
                          borderRadius: BorderRadius.circular(
                            (st.smallRadius * 1.05).clamp(5, 10),
                          ),
                          boxShadow: [
                            BoxShadow(
                              color: base.withValues(alpha: 0.22),
                              blurRadius: 6,
                              offset: const Offset(0, 2),
                            ),
                          ],
                        ),
                        child: Icon(icon, size: 16, color: Colors.white),
                      );
                    },
                  ),
                  const SizedBox(width: 12),
                ] else if (icon != null) ...[
                  SizedBox(
                    width: 24,
                    child: Icon(
                      icon,
                      size: 19,
                      color: danger ? c.danger : c.text2,
                    ),
                  ),
                  const SizedBox(width: 12),
                ],
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        title,
                        style: TextStyle(
                          fontSize: PdFont.item,
                          color: danger ? c.danger : c.text,
                        ),
                      ),
                      if (subtitle.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Text(
                            subtitle,
                            style: TextStyle(
                              fontSize: PdFont.time,
                              color: c.text3,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                // 右侧说明靠右，最多占一半宽度，过长省略
                if (value.isNotEmpty)
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: MediaQuery.sizeOf(context).width * 0.5,
                    ),
                    child: Padding(
                      padding: const EdgeInsets.only(left: 8),
                      child: Text(
                        value,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.right,
                        style: TextStyle(
                          fontSize: PdFont.summary,
                          color: c.text3,
                        ),
                      ),
                    ),
                  ),
                ?trailing,
                if (trailing == null && arrow && onTap != null)
                  Padding(
                    padding: const EdgeInsets.only(left: 4),
                    child: Icon(
                      LucideIcons.chevronRight300,
                      size: 18,
                      color: c.text4,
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

/** PdGroup：一组设置行，组间留白，行间有分割线 */
class PdGroup extends StatelessWidget {
  const PdGroup({
    super.key,
    required this.children,
    this.header = '',
    this.footer = '',
    this.indent = PdSize.gutter,
  });

  final List<Widget> children;
  final String header;
  final String footer;
  final double indent;

  @override
  Widget build(BuildContext context) {
    final c = context.pd;
    final st = context.style;
    final rows = <Widget>[];
    for (var i = 0; i < children.length; i++) {
      if (i > 0) rows.add(InsetDivider(indent: indent));
      rows.add(children[i]);
    }
    final body = st.inset
        ? Container(
            margin: const EdgeInsets.symmetric(horizontal: 14),
            decoration: st.card(c),
            clipBehavior: Clip.antiAlias,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: rows,
            ),
          )
        : Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: rows,
          );
    final pad = st.inset ? 18.0 : PdSize.gutter;
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (header.isNotEmpty)
            Padding(
              padding: EdgeInsets.fromLTRB(pad, 0, pad, 6),
              child: Text(
                header,
                style: TextStyle(
                  fontSize: PdFont.time,
                  color: c.text3,
                  fontWeight: FontWeight.w600,
                  letterSpacing: 0.2,
                ),
              ),
            ),
          body,
          if (footer.isNotEmpty)
            Padding(
              padding: EdgeInsets.fromLTRB(pad, 6, pad, 0),
              child: Text(
                footer,
                style: TextStyle(
                  fontSize: PdFont.time,
                  color: c.text3,
                  height: 1.5,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/** CountBadge：红色数字角标 */
class CountBadge extends StatelessWidget {
  const CountBadge(this.count, {super.key});

  final int count;

  @override
  Widget build(BuildContext context) {
    if (count <= 0) return const SizedBox.shrink();
    final text = count > 99 ? '99+' : '$count';
    return Container(
      constraints: const BoxConstraints(minWidth: 18),
      height: 18,
      padding: const EdgeInsets.symmetric(horizontal: 5),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: context.pd.danger,
        borderRadius: BorderRadius.circular(9),
      ),
      child: Text(
        text,
        style: const TextStyle(
          color: Colors.white,
          fontSize: PdFont.tiny,
          height: 1.1,
          fontWeight: FontWeight.w500,
        ),
      ),
    );
  }
}

/** DotBadge：红点 */
class DotBadge extends StatelessWidget {
  const DotBadge({super.key});

  @override
  Widget build(BuildContext context) => Container(
    width: 8,
    height: 8,
    decoration: BoxDecoration(color: context.pd.danger, shape: BoxShape.circle),
  );
}

/** Tag：小标签（如「待确认」） */
class Tag extends StatelessWidget {
  const Tag(this.text, {super.key, this.color, this.textColor = Colors.white});

  final String text;
  final Color? color;
  final Color textColor;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
    decoration: BoxDecoration(
      color: color ?? context.pd.danger,
      borderRadius: BorderRadius.circular(
        (context.style.smallRadius * 0.7).clamp(4.0, 8.0),
      ),
    ),
    child: Text(
      text,
      style: TextStyle(
        color: textColor,
        fontSize: PdFont.tiny,
        fontWeight: FontWeight.w500,
        height: 1.2,
      ),
    ),
  );
}

OverlayEntry? _topToastEntry;

/** toast：全局顶部提示气泡，不遮挡底部输入框与弹窗 */
void toast(BuildContext context, String msg) {
  final overlay = Overlay.maybeOf(context, rootOverlay: true);
  if (overlay == null) {
    final m = ScaffoldMessenger.maybeOf(context);
    if (m == null) return;
    m.hideCurrentSnackBar();
    m.showSnackBar(
      SnackBar(content: Text(msg), duration: const Duration(seconds: 2)),
    );
    return;
  }
  _topToastEntry?.remove();
  _topToastEntry = null;
  late final OverlayEntry entry;
  entry = OverlayEntry(
    builder: (ctx) => _TopToastBanner(
      message: msg,
      onDone: () {
        if (_topToastEntry == entry) _topToastEntry = null;
        if (entry.mounted) entry.remove();
      },
    ),
  );
  _topToastEntry = entry;
  overlay.insert(entry);
}

/** _TopToastBanner：顶部自适应轻量气泡，组件销毁时自动清理定时器 */
class _TopToastBanner extends StatefulWidget {
  const _TopToastBanner({required this.message, required this.onDone});

  final String message;
  final VoidCallback onDone;

  @override
  State<_TopToastBanner> createState() => _TopToastBannerState();
}

class _TopToastBannerState extends State<_TopToastBanner>
    with SingleTickerProviderStateMixin {
  late final AnimationController _anim;
  late final Animation<double> _fade;
  late final Animation<Offset> _slide;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _anim = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 180),
      reverseDuration: const Duration(milliseconds: 140),
    );
    _fade = CurvedAnimation(parent: _anim, curve: Curves.easeOutCubic);
    _slide = Tween(
      begin: const Offset(0, -0.35),
      end: Offset.zero,
    ).animate(_fade);
    _anim.forward();
    _timer = Timer(const Duration(seconds: 2), () async {
      if (!mounted) return;
      await _anim.reverse();
      if (mounted) widget.onDone();
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    _anim.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final top = MediaQuery.paddingOf(context).top + 10;
    return Positioned(
      top: top,
      left: 20,
      right: 20,
      child: IgnorePointer(
        child: Material(
          type: MaterialType.transparency,
          child: FadeTransition(
            opacity: _fade,
            child: SlideTransition(
              position: _slide,
              child: Center(
                child: Container(
                  constraints: const BoxConstraints(maxWidth: 420),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 9,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xEB1F2329),
                    borderRadius: BorderRadius.circular(22),
                    border: Border.all(color: Colors.white12, width: 0.6),
                    boxShadow: const [
                      BoxShadow(
                        color: Color(0x28000000),
                        blurRadius: 14,
                        offset: Offset(0, 4),
                      ),
                    ],
                  ),
                  child: Text(
                    widget.message,
                    textAlign: TextAlign.center,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 13.5,
                      height: 1.35,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/** confirm：确认对话框 */
Future<bool> confirm(
  BuildContext context, {
  required String title,
  String message = '',
  String ok = '确定',
  String cancel = '取消',
  bool danger = false,
}) async {
  final c = context.pd;
  final r = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      titlePadding: const EdgeInsets.fromLTRB(20, 20, 20, 0),
      contentPadding: const EdgeInsets.fromLTRB(20, 10, 20, 16),
      actionsPadding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
      title: Text(title),
      content: message.isEmpty ? null : Text(message),
      actions: [
        OutlinedButton(
          onPressed: () => Navigator.pop(ctx, false),
          style: OutlinedButton.styleFrom(
            foregroundColor: c.text2,
            minimumSize: const Size(64, 36),
            padding: const EdgeInsets.symmetric(horizontal: 14),
          ),
          child: Text(pdTr(cancel)),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(ctx, true),
          style: FilledButton.styleFrom(
            backgroundColor: danger ? c.danger : c.accent,
            foregroundColor: Colors.white,
            minimumSize: const Size(64, 36),
            padding: const EdgeInsets.symmetric(horizontal: 16),
          ),
          child: Text(pdTr(ok)),
        ),
      ],
    ),
  );
  return r ?? false;
}

/** confirmSend：发送文件前让用户确认，列出前几个文件名 */
Future<bool> confirmSend(
  BuildContext context,
  List<String> names, {
  String? to,
}) {
  final shown = names.take(3).map((n) => n.isEmpty ? pdTr('照片') : n).join('\n');
  final more = names.length > 3 ? pdTr('\n等 ZX0XZ 个文件', [names.length]) : '';
  return confirm(
    context,
    title: pdTr('发送到ZX0XZ', [to ?? pdTr('电脑')]),
    message: '$shown$more',
    ok: pdTr('发送'),
  );
}

/** SheetAction：底部菜单的一项 */
class SheetAction {
  const SheetAction(
    this.label, {
    this.icon,
    this.danger = false,
    this.subtitle = '',
  });

  final String label;
  final IconData? icon;
  final bool danger;
  final String subtitle;
}

/**
 * actionSheet：底部操作菜单，返回选中项下标，取消返回 null
 */
Future<int?> actionSheet(
  BuildContext context,
  List<SheetAction> actions, {
  String title = '',
}) {
  return showModalBottomSheet<int>(
    context: context,
    isScrollControlled: true,
    builder: (ctx) {
      final c = ctx.pd;
      Widget item(
        String label,
        VoidCallback onTap, {
        IconData? icon,
        bool danger = false,
        String subtitle = '',
      }) => InkWell(
        onTap: onTap,
        child: Container(
          constraints: const BoxConstraints(minHeight: 56),
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (icon != null) ...[
                Icon(icon, size: 20, color: danger ? c.danger : c.text2),
                const SizedBox(width: 8),
              ],
              Flexible(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      label,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: PdFont.body,
                        color: danger ? c.danger : c.text,
                      ),
                    ),
                    if (subtitle.isNotEmpty)
                      Text(
                        subtitle,
                        textAlign: TextAlign.center,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: PdFont.time, color: c.text3),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
      return SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(ctx).height * 0.8,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (title.isNotEmpty)
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    border: Border(
                      bottom: BorderSide(
                        color: c.divider,
                        width: PdSize.divider,
                      ),
                    ),
                  ),
                  child: Text(
                    title,
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: PdFont.summary, color: c.text3),
                  ),
                ),
              Flexible(
                child: ListView.separated(
                  shrinkWrap: true,
                  padding: EdgeInsets.zero,
                  itemCount: actions.length,
                  separatorBuilder: (_, _) =>
                      Container(height: PdSize.divider, color: c.divider),
                  itemBuilder: (_, i) => item(
                    actions[i].label,
                    () => Navigator.pop(ctx, i),
                    icon: actions[i].icon,
                    danger: actions[i].danger,
                    subtitle: actions[i].subtitle,
                  ),
                ),
              ),
              Container(height: 8, color: c.page),
              item(pdTr('取消'), () => Navigator.pop(ctx)),
            ],
          ),
        ),
      );
    },
  );
}

/** inputDialog：输入对话框，确定返回输入内容，取消返回 null */
Future<String?> inputDialog(
  BuildContext context, {
  required String title,
  String initial = '',
  String hint = '',
  String ok = '确定',
  int maxLines = 1,
}) => showDialog<String>(
  context: context,
  builder: (_) => _InputDialog(
    title: title,
    initial: initial,
    hint: hint,
    ok: ok,
    maxLines: maxLines,
  ),
);

/** _InputDialog：输入框由对话框自己持有，关闭动画结束、对话框移除后才释放 */
class _InputDialog extends StatefulWidget {
  const _InputDialog({
    required this.title,
    required this.initial,
    required this.hint,
    required this.ok,
    required this.maxLines,
  });

  final String title;
  final String initial;
  final String hint;
  final String ok;
  final int maxLines;

  @override
  State<_InputDialog> createState() => _InputDialogState();
}

class _InputDialogState extends State<_InputDialog> {
  late final TextEditingController _ctrl = TextEditingController(
    text: widget.initial,
  );

  @override
  void initState() {
    super.initState();
    // 选中文件名主体，方便直接改名
    final dot = widget.initial.lastIndexOf('.');
    _ctrl.selection = TextSelection(
      baseOffset: 0,
      extentOffset: dot > 0 ? dot : widget.initial.length,
    );
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.pd;
    return AlertDialog(
      titlePadding: const EdgeInsets.fromLTRB(20, 20, 20, 0),
      contentPadding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
      actionsPadding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
      title: Text(widget.title),
      content: TextField(
        controller: _ctrl,
        autofocus: true,
        maxLines: widget.maxLines,
        decoration: InputDecoration(hintText: widget.hint, fillColor: c.page),
        onSubmitted: widget.maxLines == 1
            ? (v) => Navigator.pop(context, v)
            : null,
      ),
      actions: [
        OutlinedButton(
          onPressed: () => Navigator.pop(context),
          style: OutlinedButton.styleFrom(
            foregroundColor: c.text2,
            minimumSize: const Size(64, 36),
            padding: const EdgeInsets.symmetric(horizontal: 14),
          ),
          child: Text(pdTr('取消')),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, _ctrl.text),
          style: FilledButton.styleFrom(
            minimumSize: const Size(64, 36),
            padding: const EdgeInsets.symmetric(horizontal: 16),
          ),
          child: Text(pdTr(widget.ok)),
        ),
      ],
    );
  }
}

/** EmptyHint：空状态 */
class EmptyHint extends StatelessWidget {
  const EmptyHint({
    super.key,
    required this.icon,
    required this.text,
    this.action = '',
    this.onAction,
  });

  final IconData icon;
  final String text;
  final String action;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final c = context.pd;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 48, color: c.text4),
            const SizedBox(height: 12),
            Text(
              text,
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 14, color: c.text3, height: 1.6),
            ),
            if (action.isNotEmpty) ...[
              const SizedBox(height: 16),
              FilledButton(onPressed: onAction, child: Text(action)),
            ],
          ],
        ),
      ),
    );
  }
}

/** SearchField：灰底圆角搜索框 */
class SearchField extends StatelessWidget {
  const SearchField({
    super.key,
    this.controller,
    this.hint = '搜索',
    this.onChanged,
    this.onSubmitted,
    this.onTap,
    this.onLongPress,
    this.readOnly = false,
    this.autofocus = false,
    this.focusNode,
  });

  final TextEditingController? controller;
  final String hint;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final bool readOnly;
  final bool autofocus;
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context) {
    final c = context.pd;
    final st = context.style;
    final border = st.outline > 0
        ? OutlineInputBorder(
            borderRadius: BorderRadius.circular(st.smallRadius),
            borderSide: BorderSide(color: c.divider, width: 0.8),
          )
        : OutlineInputBorder(
            borderRadius: BorderRadius.circular(st.smallRadius),
            borderSide: BorderSide.none,
          );
    return GestureDetector(
      onLongPress: onLongPress,
      child: SizedBox(
        height: 36,
        child: TextField(
          controller: controller,
          focusNode: focusNode,
          readOnly: readOnly,
          autofocus: autofocus,
          onTap: onTap,
          onChanged: onChanged,
          onSubmitted: onSubmitted,
          // 撑满 36 高的底框，文字垂直居中
          expands: true,
          maxLines: null,
          textAlignVertical: TextAlignVertical.center,
          textInputAction: TextInputAction.search,
          style: TextStyle(fontSize: 13.5, color: c.text),
          decoration: InputDecoration(
            hintText: pdTr(hint),
            hintMaxLines: 1,
            hintStyle: TextStyle(
              fontSize: 13.5,
              color: c.text3,
              overflow: TextOverflow.ellipsis,
            ),
            fillColor: st.outline > 0 ? c.field : c.input,
            contentPadding: EdgeInsets.zero,
            prefixIcon: Icon(LucideIcons.search300, size: 15, color: c.text3),
            prefixIconConstraints: const BoxConstraints(minWidth: 34),
            border: border,
            enabledBorder: border,
            focusedBorder: st.outline > 0
                ? OutlineInputBorder(
                    borderRadius: BorderRadius.circular(st.smallRadius),
                    borderSide: BorderSide(color: c.accent, width: 1.0),
                  )
                : border,
          ),
        ),
      ),
    );
  }
}
