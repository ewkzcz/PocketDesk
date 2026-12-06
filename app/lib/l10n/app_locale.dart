import 'en.dart';
import 'catalogs.dart';

abstract final class PdLocale {
  static String language = 'zh';

  static const labels = {
    'zh': '简体中文',
    'en': 'English',
    'ar': 'العربية',
    'fr': 'Français',
    'ru': 'Русский',
    'es': 'Español',
    'ja': '日本語',
  };

  static String supported(String? code) =>
      labels.containsKey(code) ? code! : 'en';
}

final _argument = RegExp(r'ZX(\d+)XZ');

const _readerMessages = <String, Map<String, String>>{
  'en': {
    '书签与评论': 'Bookmarks and comments',
    '添加书签': 'Add bookmark',
    '添加评论': 'Add comment',
    '书签名称': 'Bookmark name',
    '书签': 'Bookmark',
    '写下评论': 'Write a comment',
    '编辑评论': 'Edit comment',
    '评论': 'Comment',
    '这份文档还没有书签或评论': 'No bookmarks or comments yet',
    '删除这条记录？': 'Delete this item?',
    '此操作无法撤销。': 'This action cannot be undone.',
    '阅读位置': 'Reading position',
  },
  'fr': {
    '书签与评论': 'Signets et commentaires',
    '添加书签': 'Ajouter un signet',
    '添加评论': 'Ajouter un commentaire',
    '书签名称': 'Nom du signet',
    '书签': 'Signet',
    '写下评论': 'Écrire un commentaire',
    '编辑评论': 'Modifier le commentaire',
    '评论': 'Commentaire',
    '这份文档还没有书签或评论': 'Aucun signet ni commentaire pour le moment',
    '删除这条记录？': 'Supprimer cet élément ?',
    '此操作无法撤销。': 'Cette action est irréversible.',
    '阅读位置': 'Position de lecture',
  },
  'es': {
    '书签与评论': 'Marcadores y comentarios',
    '添加书签': 'Añadir marcador',
    '添加评论': 'Añadir comentario',
    '书签名称': 'Nombre del marcador',
    '书签': 'Marcador',
    '写下评论': 'Escribe un comentario',
    '编辑评论': 'Editar comentario',
    '评论': 'Comentario',
    '这份文档还没有书签或评论': 'Aún no hay marcadores ni comentarios',
    '删除这条记录？': '¿Eliminar este elemento?',
    '此操作无法撤销。': 'Esta acción no se puede deshacer.',
    '阅读位置': 'Posición de lectura',
  },
  'ja': {
    '书签与评论': 'ブックマークとコメント',
    '添加书签': 'ブックマークを追加',
    '添加评论': 'コメントを追加',
    '书签名称': 'ブックマーク名',
    '书签': 'ブックマーク',
    '写下评论': 'コメントを書く',
    '编辑评论': 'コメントを編集',
    '评论': 'コメント',
    '这份文档还没有书签或评论': 'ブックマークやコメントはまだありません',
    '删除这条记录？': 'この項目を削除しますか？',
    '此操作无法撤销。': 'この操作は取り消せません。',
    '阅读位置': '読書位置',
  },
  'ru': {
    '书签与评论': 'Закладки и комментарии',
    '添加书签': 'Добавить закладку',
    '添加评论': 'Добавить комментарий',
    '书签名称': 'Название закладки',
    '书签': 'Закладка',
    '写下评论': 'Написать комментарий',
    '编辑评论': 'Изменить комментарий',
    '评论': 'Комментарий',
    '这份文档还没有书签或评论': 'Закладок и комментариев пока нет',
    '删除这条记录？': 'Удалить эту запись?',
    '此操作无法撤销。': 'Это действие нельзя отменить.',
    '阅读位置': 'Место чтения',
  },
  'ar': {
    '书签与评论': 'الإشارات المرجعية والتعليقات',
    '添加书签': 'إضافة إشارة مرجعية',
    '添加评论': 'إضافة تعليق',
    '书签名称': 'اسم الإشارة المرجعية',
    '书签': 'إشارة مرجعية',
    '写下评论': 'اكتب تعليقًا',
    '编辑评论': 'تعديل التعليق',
    '评论': 'تعليق',
    '这份文档还没有书签或评论': 'لا توجد إشارات مرجعية أو تعليقات بعد',
    '删除这条记录？': 'هل تريد حذف هذا العنصر؟',
    '此操作无法撤销。': 'لا يمكن التراجع عن هذا الإجراء.',
    '阅读位置': 'موضع القراءة',
  },
};

String pdTr(String message, [List<Object?> arguments = const []]) {
  final language = PdLocale.language;
  final messages = language == 'en'
      ? englishMessages
      : localizedMessages[language];
  final translated = language == 'zh'
      ? message
      : (messages?[message] ??
            _readerMessages[language]?[message] ??
            englishMessages[message] ??
            _readerMessages['en']?[message] ??
            message);
  if (arguments.isEmpty) return translated;
  return translated.replaceAllMapped(_argument, (match) {
    final index = int.parse(match[1]!);
    return index < arguments.length ? '${arguments[index]}' : match[0]!;
  });
}

const _formattedErrors = [
  '文档模型返回 HTTP ZX0XZ',
  '找不到设备：ZX0XZ',
  '发送失败：ZX0XZ',
  '截屏失败：ZX0XZ',
  'ZX0XZ：上传中断',
  '电脑上找不到 ZX0XZ 命令',
  '准备 Pi 供应商配置失败: ZX0XZ',
];

final _errorMatchers = [
  for (final key in _formattedErrors)
    RegExp('^${RegExp.escape(key).replaceFirst('ZX0XZ', r'([\s\S]+)')}\$'),
];

String pdError(String message) {
  for (var i = 0; i < _errorMatchers.length; i++) {
    final matched = _errorMatchers[i].firstMatch(message);
    if (matched != null) {
      return pdTr(_formattedErrors[i], [matched[1]]);
    }
  }
  return pdTr(message);
}
