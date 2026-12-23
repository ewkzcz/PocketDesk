/**
 * 手机端设置：外观、传输（仅 Wi-Fi、低电量暂停、同时传输数）、生物识别与当前电脑，保存在本地偏好里。
 */
library;

import '../l10n/app_locale.dart';
import '../net/document_model.dart';

import 'dart:math';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

/** AppSettings：设置项，变化时通知界面 */
class AppSettings extends ChangeNotifier {
  AppSettings(this._prefs);

  final SharedPreferences _prefs;

  /** load：读取偏好 */
  static Future<AppSettings> load() async =>
      AppSettings(await SharedPreferences.getInstance());

  /** themeMode：跟随系统 / 浅色 / 深色 */
  ThemeMode get themeMode => switch (_prefs.getString('theme')) {
    'light' => ThemeMode.light,
    'dark' => ThemeMode.dark,
    _ => ThemeMode.system,
  };

  set themeMode(ThemeMode m) {
    _prefs.setString('theme', m.name);
    notifyListeners();
  }

  /** themeLabel：外观设置的展示文字 */
  String get themeLabel => switch (themeMode) {
    ThemeMode.light => pdTr('浅色'),
    ThemeMode.dark => pdTr('深色'),
    ThemeMode.system => pdTr('跟随系统'),
  };

  /** styleId：界面风格标识（微信、Codex、QQ、Claude、冰川玻璃、极光、新粗野、纸刊） */
  String get styleId => _prefs.getString('style') ?? 'wechat';

  set styleId(String v) {
    _prefs.setString('style', v);
    notifyListeners();
  }

  String get markdownFont => switch (_prefs.getString('markdownFont')) {
    'serif' => 'serif',
    'wenkai' => 'wenkai',
    _ => 'sans',
  };

  set markdownFont(String value) {
    _prefs.setString('markdownFont', switch (value) {
      'serif' => 'serif',
      'wenkai' => 'wenkai',
      _ => 'sans',
    });
    notifyListeners();
  }

  String get language => _prefs.getString('language') ?? 'zh';

  void useDeviceLanguage(String code) {
    if (!_prefs.containsKey('language')) {
      _prefs.setString('language', PdLocale.supported(code));
    }
  }

  set language(String value) {
    _prefs.setString('language', value);
    notifyListeners();
  }

  String get historyGrouping => _prefs.getString('historyGrouping') ?? 'recent';
  bool get historyOldestFirst => _prefs.getBool('historyOldestFirst') ?? false;

  void setHistoryOrder(String grouping, {required bool oldestFirst}) {
    _prefs.setString('historyGrouping', grouping);
    _prefs.setBool('historyOldestFirst', oldestFirst);
    notifyListeners();
  }

  /** avatarSpec：头像设置（preset:编号 或 file:路径），空表示用默认头像；键为 me 或会话类型 */
  String avatarSpec(String key) => _prefs.getString('avatar:$key') ?? '';

  void setAvatarSpec(String key, String spec) {
    spec.isEmpty
        ? _prefs.remove('avatar:$key')
        : _prefs.setString('avatar:$key', spec);
    notifyListeners();
  }

  /** nickname：我的昵称，显示在通讯录与聊天里 */
  String get nickname => _prefs.getString('nickname') ?? '';

  set nickname(String v) {
    v.isEmpty ? _prefs.remove('nickname') : _prefs.setString('nickname', v);
    notifyListeners();
  }

  /** presetAgent：通讯录模板上次选用的 Agent */
  String presetAgent(String id) => _prefs.getString('presetAgent:$id') ?? '';

  void setPresetAgent(String id, String kind) =>
      _prefs.setString('presetAgent:$id', kind);

  /** presetParams：通讯录模板上次填写的参数（JSON 文本） */
  String presetParams(String id) => _prefs.getString('presetParams:$id') ?? '';

  void setPresetParams(String id, String json) =>
      _prefs.setString('presetParams:$id', json);

  /** wifiOnly：仅在 Wi-Fi 下传输 */
  bool get wifiOnly => _prefs.getBool('wifiOnly') ?? false;
  set wifiOnly(bool v) => _set('wifiOnly', v);

  /** allowProxy：连接电脑与配对时是否允许走系统代理/梯子（默认关闭，直连电脑） */
  bool get allowProxy => _prefs.getBool('allowProxy') ?? false;
  set allowProxy(bool v) => _set('allowProxy', v);

  /** pauseOnLowBattery：低电量时暂停传输 */
  bool get pauseOnLowBattery => _prefs.getBool('pauseLowBattery') ?? true;
  set pauseOnLowBattery(bool v) => _set('pauseLowBattery', v);

  /** concurrency：同时传输的文件数（1~6，默认 3） */
  int get concurrency => (_prefs.getInt('concurrency') ?? 3).clamp(1, 6);

  set concurrency(int v) {
    _prefs.setInt('concurrency', v.clamp(1, 6));
    notifyListeners();
  }

  /** autoReceive：电脑发来的文件自动下载到手机 */
  bool get autoReceive => _prefs.getBool('autoReceive') ?? true;
  set autoReceive(bool v) => _set('autoReceive', v);

  /** annotationConfig：AI 增强阅读设置（与电脑端设置同步后缓存在本地） */
  DocumentAnnotationConfig get annotationConfig => DocumentAnnotationConfig.parse(_prefs.getString('annotationConfig') ?? '');

  set annotationConfig(DocumentAnnotationConfig v) {
    _prefs.setString('annotationConfig', v.encode());
    notifyListeners();
  }

  /** autoAnnotation：首次阅读自动生成 AI 增强阅读 */
  bool get autoAnnotation => annotationConfig.autoOnFirstOpen;
  set autoAnnotation(bool v) {
    annotationConfig = annotationConfig.copyWith(autoOnFirstOpen: v);
  }

  /** doubleTapAnnotation：双击正文生成定点解读 */
  bool get doubleTapAnnotation => annotationConfig.explainOnDoubleTap;
  set doubleTapAnnotation(bool v) {
    annotationConfig = annotationConfig.copyWith(explainOnDoubleTap: v);
  }

  /** phoneRoot：手机工作空间目录，未设置时用默认位置 */
  String? get phoneRoot => _prefs.getString('phoneRoot');

  set phoneRoot(String? v) {
    v == null ? _prefs.remove('phoneRoot') : _prefs.setString('phoneRoot', v);
    notifyListeners();
  }

  /** installId：这次安装的固定编号，重新配对同一台电脑时电脑据此替换旧记录 */
  String get installId {
    var id = _prefs.getString('installId');
    if (id == null || id.isEmpty) {
      final r = Random.secure();
      id = List.generate(
        16,
        (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0'),
      ).join();
      _prefs.setString('installId', id);
    }
    return id;
  }

  /** manualAddress：某台电脑手动选定的连接地址，为空时自动选择 */
  String manualAddress(String hostId) => _prefs.getString('addr:$hostId') ?? '';

  void setManualAddress(String hostId, String v) {
    v.isEmpty
        ? _prefs.remove('addr:$hostId')
        : _prefs.setString('addr:$hostId', v);
    notifyListeners();
  }

  /** biometric：打开 App、进入 Agent 会话或终端时验证 */
  bool get biometric => _prefs.getBool('biometric') ?? true;
  set biometric(bool v) => _set('biometric', v);

  /** graceMinutes：验证后多少分钟内免验证（0 表示每次都验证） */
  int get graceMinutes => _prefs.getInt('grace') ?? 5;

  set graceMinutes(int v) {
    _prefs.setInt('grace', v);
    notifyListeners();
  }

  /** currentHost：当前使用的电脑 */
  String get currentHost => _prefs.getString('host') ?? '';

  set currentHost(String id) {
    _prefs.setString('host', id);
    notifyListeners();
  }

  /** onboardingDone：已提示过后台运行白名单 */
  bool get backgroundHintShown => _prefs.getBool('bgHint') ?? false;
  set backgroundHintShown(bool v) => _set('bgHint', v);

  /** _set：写布尔值并通知 */
  void _set(String k, bool v) {
    _prefs.setBool(k, v);
    notifyListeners();
  }

  /** readerFontSize：小说阅读字号 */
  double get readerFontSize => _prefs.getDouble('readerFont') ?? 19;
  set readerFontSize(double v) {
    _prefs.setDouble('readerFont', v.clamp(14, 30));
    notifyListeners();
  }

  /** readerLineHeight：小说阅读行距倍数 */
  double get readerLineHeight => _prefs.getDouble('readerLine') ?? 1.85;
  set readerLineHeight(double v) {
    _prefs.setDouble('readerLine', v);
    notifyListeners();
  }

  /** readerTheme：小说阅读底色（paper 纸张、green 护眼、night 夜间，空为跟随系统） */
  String get readerTheme => _prefs.getString('readerTheme') ?? '';
  set readerTheme(String v) {
    _prefs.setString('readerTheme', v);
    notifyListeners();
  }
}
