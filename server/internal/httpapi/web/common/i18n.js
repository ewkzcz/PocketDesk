(function () {
  'use strict';
  var languages = { zh: '简体中文', en: 'English', ar: 'العربية', fr: 'Français', ru: 'Русский', es: 'Español', ja: '日本語' };
  var language = navigator.language.split('-')[0].toLowerCase();
  if (!Object.hasOwn(languages, language)) { language = 'en'; }
  try { language = localStorage.getItem('pd.language') || language; } catch (_) {}
  if (!Object.hasOwn(languages, language)) { language = 'en'; }
  document.documentElement.lang = language === 'zh' ? 'zh-CN' : language;
  document.documentElement.dir = language === 'ar' ? 'rtl' : 'ltr';
  var selected = window.PdMessages[language] || {};
  var catalog = window.PdMessages.en;
  function lookup(key) { return Object.hasOwn(selected, key) ? selected[key] : catalog[key]; }

  function text(value, args) {
    if (typeof value !== 'string') { return value; }
    var translated = value;
    if (language !== 'zh') {
      if (Object.hasOwn(selected, value) || Object.hasOwn(catalog, value)) {
        translated = lookup(value);
      } else {
        var trimmed = value.trim();
        if (trimmed && (Object.hasOwn(selected, trimmed) || Object.hasOwn(catalog, trimmed))) {
          translated = value.replace(trimmed, function () { return lookup(trimmed); });
        }
      }
    }
    return args ? translated.replace(/ZX(\d+)XZ/g, function (token, i) {
      return i < args.length ? String(args[i]) : token;
    }) : translated;
  }

  function localizeError(value) {
    if (typeof value !== 'string') { return value; }
    var m = /^(文档模型返回 HTTP |找不到设备：|发送失败：|截屏失败：)([\s\S]+)$/.exec(value);
    if (m) { return text(m[1] + 'ZX0XZ', [m[2]]); }
    m = /^([\s\S]+)：上传中断$/.exec(value);
    if (m) { return text('ZX0XZ：上传中断', [m[1]]); }
    m = /^电脑上找不到 (.+) 命令$/.exec(value);
    if (m) { return text('电脑上找不到 ZX0XZ 命令', [m[1]]); }
    m = /^准备 Pi 供应商配置失败: ([\s\S]+)$/.exec(value);
    return m ? text('准备 Pi 供应商配置失败: ZX0XZ', [m[1]]) : text(value);
  }

  function escape(value) {
    return value.replace(/[&<>"']/g, function (char) {
      return { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[char];
    });
  }

  function html(value) {
    if (language === 'zh') { return value; }
    return value.split(/(<[^>]*>|^[^<]*>|<[^>]*$)/).map(function (part) {
      if (part.includes('<') || part.includes('>')) {
        return part.replace(/((?:title|placeholder|aria-label|data-title|data-prompt|alt)=")([^"]*)"/g, function (match, prefix, label) {
          var translated = text(label);
          return translated === label ? match : prefix + escape(translated) + '"';
        });
      }
      var translated = text(part);
      return translated === part ? part : escape(translated);
    }).join('');
  }

  window.PdI18n = {
    language: language,
    languages: languages,
    options: function () {
      return Object.entries(languages).map(function (entry) {
        return '<option value="' + entry[0] + '"' + (entry[0] === language ? ' selected' : '') + '>' + entry[1] + '</option>';
      }).join('');
    },
    text: text,
    error: localizeError,
    html: html,
    choose: function (next) {
      if (!Object.hasOwn(languages, next)) { return; }
      try { localStorage.setItem('pd.language', next); } catch (_) { return; }
      location.reload();
    }
  };
})();
