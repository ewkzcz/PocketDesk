/**
 * AI 助手设置：新建或修改纯 AI 对话的名称与角色预设提示词。
 */
library;

import '../../l10n/app_locale.dart';
import 'package:flutter/material.dart';

import '../tokens.dart';

/** AiAssistantDraft：对话框返回的助手名称与角色提示词 */
class AiAssistantDraft {
  const AiAssistantDraft(this.name, this.prompt);

  final String name;
  final String prompt;
}

/** showAiAssistantDialog：打开 AI 助手设置对话框，取消时返回空 */
Future<AiAssistantDraft?> showAiAssistantDialog(
  BuildContext context, {
  String name = '',
  String prompt = '',
}) => showDialog<AiAssistantDraft>(
  context: context,
  builder: (_) => _AiAssistantDialog(name: name, prompt: prompt),
);

class _AiAssistantDialog extends StatefulWidget {
  const _AiAssistantDialog({
    required this.name,
    required this.prompt,
  });

  final String name;
  final String prompt;

  @override
  State<_AiAssistantDialog> createState() => _AiAssistantDialogState();
}

class _AiAssistantDialogState extends State<_AiAssistantDialog> {
  late final TextEditingController _name = TextEditingController(text: widget.name);
  late final TextEditingController _prompt = TextEditingController(text: widget.prompt);

  @override
  void dispose() {
    _name.dispose();
    _prompt.dispose();
    super.dispose();
  }

  void _save() => Navigator.pop(
    context,
    AiAssistantDraft(_name.text.trim(), _prompt.text.trim()),
  );

  @override
  Widget build(BuildContext context) {
    final c = context.pd;
    return AlertDialog(
      titlePadding: const EdgeInsets.fromLTRB(20, 20, 20, 0),
      contentPadding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
      actionsPadding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
      title: Text(pdTr('AI 助手设置')),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                controller: _name,
                textInputAction: TextInputAction.next,
                decoration: InputDecoration(
                  labelText: pdTr('助手名称'),
                  hintText: pdTr('如：翻译助手、代码审查'),
                  fillColor: c.page,
                ),
              ),
              const SizedBox(height: 16),
              TextField(
                controller: _prompt,
                minLines: 4,
                maxLines: 8,
                keyboardType: TextInputType.multiline,
                decoration: InputDecoration(
                  labelText: pdTr('角色预设提示词'),
                  hintText: pdTr('你是一名……'),
                  alignLabelWithHint: true,
                  fillColor: c.page,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                pdTr('每轮对话都会放在你的消息前面发给模型；留空则使用默认助手。'),
                style: TextStyle(fontSize: PdFont.time, height: 1.5, color: c.text3),
              ),
            ],
          ),
        ),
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
          onPressed: _save,
          style: FilledButton.styleFrom(
            minimumSize: const Size(64, 36),
            padding: const EdgeInsets.symmetric(horizontal: 16),
          ),
          child: Text(pdTr('保存')),
        ),
      ],
    );
  }
}
