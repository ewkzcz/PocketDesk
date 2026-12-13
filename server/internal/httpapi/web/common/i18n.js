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

  function extractErrorText(value) {
    if (typeof value === 'string') { return value; }
    if (value && typeof value === 'object' && typeof value.message === 'string') { return value.message; }
    return '';
  }

  function localizeError(value) {
    var raw = extractErrorText(value).trim();
    if (!raw) { return typeof value === 'string' ? value : ''; }
    // 外部工具与浏览器原生 fetch 抛出的底层网络异常，换成用户能看懂的说明
    if ((value && typeof value === 'object' && value.name === 'AbortError') ||
        /网络连接超时|timed?\s*out|deadline exceeded|ETIMEDOUT|signal is aborted|the user aborted a request/i.test(raw)) {
      return text('网络有点慢，连接电脑超时了，请稍后重试');
    }
    if (/内部错误|failed to fetch|load failed|networkerror|network request failed|the internet connection appears to be offline|could not connect to|specified hostname could not be found|unexpected end of json|json parse error|network\s+(connection|error|is unreachable)|connection\s+(timed out|reset|refused|aborted|closed)|err_connection|err_network|err_internet|err_name_not_resolved|i\/o timeout|dial tcp|tls handshake|socket hang up|ECONN[A-Z]*|ENETUNREACH|EAI_AGAIN|^EOF$|^cancelled$/i.test(raw)) {
      return text('网络不太稳定，请稍后重试');
    }
    var m = /^(文档模型返回 HTTP |找不到设备：|发送失败：|截屏失败：)([\s\S]+)$/.exec(raw);
    if (m) { return text(m[1] + 'ZX0XZ', [m[2]]); }
    m = /^([\s\S]+)：上传中断$/.exec(raw);
    if (m) { return text('ZX0XZ：上传中断', [m[1]]); }
    m = /^电脑上找不到 (.+) 命令$/.exec(raw);
    if (m) { return text('电脑上找不到 ZX0XZ 命令', [m[1]]); }
    m = /^准备 Pi 供应商配置失败: ([\s\S]+)$/.exec(raw);
    return m ? text('准备 Pi 供应商配置失败: ZX0XZ', [m[1]]) : text(raw);
  }

  function safeFetch(url, options) {
    var keepAbort = options && options.keepAbort;
    var opts = options;
    if (options && Object.hasOwn(options, 'keepAbort')) {
      opts = Object.assign({}, options);
      delete opts.keepAbort;
    }
    return fetch(url, opts).catch(function (err) {
      if (err && err.name === 'AbortError' && keepAbort) { throw err; }
      var e = new Error(localizeError(err) || text('网络不太稳定，请稍后重试'));
      if (err && err.name) { e.causeName = err.name; }
      throw e;
    });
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
    fetch: safeFetch,
    html: html,
    choose: function (next) {
      if (!Object.hasOwn(languages, next)) { return; }
      try { localStorage.setItem('pd.language', next); } catch (_) { return; }
      location.reload();
    }
  };
})();
