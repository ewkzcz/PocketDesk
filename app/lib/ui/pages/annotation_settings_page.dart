/**
 * AI 增强阅读设置：首次阅读自动生成、双击定点解读、侧重模式与提示词、批注密度。
 * 从文档阅读页的设置按钮可直接进入，电脑端与 App 共用同一份配置。
 */
library;

import '../../l10n/app_locale.dart';

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:provider/provider.dart';

import '../../core/settings.dart';
import '../../net/api.dart';
import '../../net/document_model.dart';
import '../tokens.dart';
import '../widgets.dart';

class AnnotationSettingsPage extends StatefulWidget {
  const AnnotationSettingsPage({super.key, this.api});

  final PdApi? api;

  @override
  State<AnnotationSettingsPage> createState() => _AnnotationSettingsPageState();
}

class _AnnotationSettingsPageState extends State<AnnotationSettingsPage> {
  AppSettings? _settings;
  DocumentAnnotationConfig _cfg = const DocumentAnnotationConfig();
  final _prompt = TextEditingController();
  bool _busy = false;
  bool _dirty = false;

  @override
  void initState() {
    super.initState();
    try {
      _settings = context.read<AppSettings>();
    } catch (_) {
      _settings = null;
    }
    _cfg = _settings?.annotationConfig ?? const DocumentAnnotationConfig();
    _prompt.text = _cfg.activeMode.prompt;
    _syncRemote();
  }

  Future<void> _syncRemote() async {
    final api = widget.api;
    if (api == null) return;
    try {
      final remote = await loadDocumentAnnotationConfig(api);
      if (!mounted || _dirty) return;
      setState(() {
        _cfg = remote;
        _prompt.text = remote.activeMode.prompt;
      });
      _settings?.annotationConfig = remote;
    } catch (_) {}
  }

  @override
  void dispose() {
    _prompt.dispose();
    super.dispose();
  }

  DocumentAnnotationConfig _withCurrentPrompt() {
    final cur = _cfg.activeModeId;
    final modes = [
      for (final m in _cfg.modes)
        if (m.id == cur) m.copyWith(prompt: _prompt.text.trim()) else m,
    ];
    return _cfg.copyWith(modes: modes);
  }

  void _switchMode(String? id) {
    if (id == null || id == _cfg.activeModeId) return;
    final saved = _withCurrentPrompt();
    final next = saved.modes.where((m) => m.id == id).firstOrNull;
    setState(() {
      _cfg = saved.copyWith(activeModeId: id);
      _prompt.text = next?.prompt ?? '';
      _dirty = true;
    });
  }

  Future<void> _addMode() async {
    final nameCtrl = TextEditingController();
    final promptCtrl = TextEditingController();
    final result = await showDialog<({String name, String prompt})>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(pdTr('新增侧重模式')),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: nameCtrl,
              maxLength: 60,
              decoration: InputDecoration(labelText: pdTr('模式名称'), hintText: pdTr('如：专有名词精解、重难点深挖'), counterText: ''),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: promptCtrl,
              minLines: 4,
              maxLines: 8,
              maxLength: 2000,
              decoration: InputDecoration(
                labelText: pdTr('提示词'),
                hintText: pdTr('描述要侧重挖掘哪些词条、从什么角度讲解'),
                counterText: '',
              ),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(pdTr('取消'))),
          FilledButton(
            onPressed: () {
              final name = nameCtrl.text.trim();
              final prompt = promptCtrl.text.trim();
              if (name.isEmpty || prompt.isEmpty) {
                toast(ctx, pdTr('名称和提示词不能为空'));
                return;
              }
              Navigator.pop(ctx, (name: name, prompt: prompt));
            },
            child: Text(pdTr('保存')),
          ),
        ],
      ),
    );
    nameCtrl.dispose();
    promptCtrl.dispose();
    if (result == null || !mounted) return;
    final saved = _withCurrentPrompt();
    final mode = AnnotationModeConfig(
      id: 'am-${DateTime.now().millisecondsSinceEpoch}',
      name: result.name,
      prompt: result.prompt,
    );
    setState(() {
      _cfg = saved.copyWith(modes: [...saved.modes, mode], activeModeId: mode.id);
      _prompt.text = mode.prompt;
      _dirty = true;
    });
  }

  void _resetCurrentPrompt() {
    final saved = _withCurrentPrompt();
    final cur = saved.activeMode;
    final def = DocumentAnnotationConfig.defaultModeFor(cur.id);
    final modes = [
      for (final m in saved.modes)
        if (m.id == cur.id) m.copyWith(prompt: def.prompt) else m,
    ];
    setState(() {
      _cfg = saved.copyWith(modes: modes);
      _prompt.text = def.prompt;
      _dirty = true;
    });
    toast(context, pdTr('已重置为初始提示词'));
  }

  Future<void> _deleteCurrentMode() async {
    final cur = _cfg.activeMode;
    if (cur.builtIn) return;
    final ok = await confirm(
      context,
      title: pdTr('删除这个侧重模式？'),
      message: cur.name,
      ok: pdTr('删除'),
      danger: true,
    );
    if (!ok || !mounted) return;
    final saved = _withCurrentPrompt();
    var modes = saved.modes.where((m) => m.id != cur.id).toList();
    if (modes.isEmpty) modes = DocumentAnnotationConfig.defaultModes.toList();
    final next = modes.first;
    setState(() {
      _cfg = saved.copyWith(modes: modes, activeModeId: next.id);
      _prompt.text = next.prompt;
      _dirty = true;
    });
  }

  Future<void> _save() async {
    if (_busy) return;
    final saved = _withCurrentPrompt();
    if (saved.activeMode.prompt.isEmpty) {
      toast(context, pdTr('当前侧重模式的提示词不能为空'));
      return;
    }
    setState(() => _busy = true);
    _settings?.annotationConfig = saved;
    var finalCfg = saved;
    final api = widget.api;
    if (api != null) {
      try {
        finalCfg = await saveDocumentAnnotationConfig(api, saved);
        if (!mounted) return;
        _settings?.annotationConfig = finalCfg;
      } on ApiException catch (e) {
        if (mounted) toast(context, pdTr(e.message));
      } catch (_) {}
    }
    if (!mounted) return;
    setState(() {
      _cfg = finalCfg;
      _prompt.text = finalCfg.activeMode.prompt;
      _dirty = false;
      _busy = false;
    });
    toast(context, pdTr('已保存 AI 增强阅读设置'));
  }

  Widget _card(PdColors c, List<Widget> children) => Padding(
    padding: const EdgeInsets.only(bottom: 14),
    child: Material(
      color: c.card,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: c.divider, width: 0.6),
      ),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 6, 14, 12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final c = context.pd;
    final mode = _cfg.modes.where((m) => m.id == _cfg.activeModeId).firstOrNull ?? _cfg.modes.first;
    final densityItems = <(String, String, String)>[
      ('low', pdTr('精简'), pdTr('约 6–10 条，只标最关键的陌生名词')),
      ('medium', pdTr('适中'), pdTr('约 10–18 条，兼顾重点与覆盖')),
      ('high', pdTr('密集'), pdTr('约 18–30 条，尽量覆盖专有名词与术语')),
    ];
    return Scaffold(
      appBar: PdBar(title: pdTr('AI 增强阅读设置')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 32),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 0, 4, 10),
            child: Text(
              pdTr('在文档正文的陌生专有名词旁显示光点，点开即可查看简短解读与可能追问。'),
              style: TextStyle(fontSize: PdFont.summary, color: c.text3, height: 1.5),
            ),
          ),
          _card(c, [
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(pdTr('首次阅读自动生成')),
              subtitle: Text(pdTr('第一次打开这篇文档时自动提取术语级的 AI 增强阅读词条'), style: TextStyle(fontSize: PdFont.tiny, color: c.text3)),
              value: _cfg.autoOnFirstOpen,
              onChanged: _busy ? null : (v) => setState(() {
                _cfg = _cfg.copyWith(autoOnFirstOpen: v);
                _dirty = true;
              }),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(pdTr('长按或右键定点解读')),
              subtitle: Text(pdTr('长按手机屏幕或电脑端右键菜单中显示「AI 解读」选项，与复制等操作一起弹出'), style: TextStyle(fontSize: PdFont.tiny, color: c.text3)),
              value: _cfg.explainOnDoubleTap,
              onChanged: _busy ? null : (v) => setState(() {
                _cfg = _cfg.copyWith(explainOnDoubleTap: v);
                _dirty = true;
              }),
            ),
          ]),
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 4, 4, 8),
            child: Row(
              children: [
                Text(pdTr('侧重模式'), style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: c.text)),
                const Spacer(),
                TextButton.icon(
                  onPressed: _busy ? null : _addMode,
                  icon: const Icon(LucideIcons.plus300, size: 15),
                  label: Text(pdTr('新增侧重模式')),
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                ),
              ],
            ),
          ),
          _card(c, [
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: DropdownButtonFormField<String>(
                key: ValueKey(_cfg.activeModeId),
                initialValue: _cfg.activeModeId,
                decoration: InputDecoration(labelText: pdTr('当前侧重模式')),
                items: [
                  for (final m in _cfg.modes)
                    DropdownMenuItem(value: m.id, child: Text(m.builtIn ? m.name : '${m.name}${pdTr('（自定义）')}')),
                ],
                onChanged: _busy ? null : _switchMode,
              ),
            ),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton.icon(
                  onPressed: _busy ? null : _resetCurrentPrompt,
                  icon: const Icon(LucideIcons.rotateCcw300, size: 14),
                  label: Text(pdTr('重置提示词')),
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                ),
                if (!mode.builtIn) ...[
                  const SizedBox(width: 6),
                  TextButton.icon(
                    onPressed: _busy ? null : _deleteCurrentMode,
                    icon: const Icon(LucideIcons.trash300, size: 14),
                    label: Text(pdTr('删除当前模式')),
                    style: TextButton.styleFrom(
                      foregroundColor: c.danger,
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                      minimumSize: Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                  ),
                ],
              ],
            ),
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: TextField(
                controller: _prompt,
                enabled: !_busy,
                minLines: 5,
                maxLines: 10,
                maxLength: 2000,
                onChanged: (_) => _dirty = true,
                decoration: InputDecoration(
                  labelText: pdTr('提示词'),
                  helperText: pdTr('切换上方模式时这里会显示对应提示词，可以直接修改后保存。'),
                  helperMaxLines: 2,
                  counterText: '',
                ),
              ),
            ),
          ]),
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 4, 4, 8),
            child: Text(pdTr('批注密度'), style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: c.text)),
          ),
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Column(
              children: [
                for (final item in densityItems) ...[
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(12),
                      onTap: _busy ? null : () => setState(() {
                        _cfg = _cfg.copyWith(density: item.$1);
                        _dirty = true;
                      }),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                        decoration: BoxDecoration(
                          color: _cfg.density == item.$1 ? c.accentSoft : c.card,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: _cfg.density == item.$1 ? c.accent : c.divider, width: _cfg.density == item.$1 ? 1.2 : 0.6),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              _cfg.density == item.$1 ? LucideIcons.circleCheck300 : LucideIcons.circle300,
                              size: 19,
                              color: _cfg.density == item.$1 ? c.accent : c.text4,
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(item.$2, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: _cfg.density == item.$1 ? c.accent : c.text)),
                                  const SizedBox(height: 2),
                                  Text(item.$3, style: TextStyle(fontSize: 12, color: c.text3)),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: Text(pdTr('密度决定每次提取的词条数量上限；密集会覆盖更多陌生专有名词、缩写与术语。'), style: TextStyle(fontSize: PdFont.tiny, color: c.text3)),
                ),
              ],
            ),
          ),
          const SizedBox(height: 6),
          SizedBox(
            width: double.infinity,
            child: FilledButton(
              onPressed: _busy ? null : _save,
              child: Text(pdTr('保存 AI 增强阅读设置')),
            ),
          ),
        ],
      ),
    );
  }
}
