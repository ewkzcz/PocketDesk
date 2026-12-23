/**
 * 桌面端：布局对齐微信桌面版——左侧图标栏、中间列表、右侧内容。
 * 会话、聊天、审批、文件传输助手与手机端共用同一组接口（以「电脑」身份），两端记录与状态保持一致；
 * 桌面端特有：生成配对二维码、管理手机工作空间、电脑端设置。
 */
(function () {
  'use strict';

  var pdT = PdI18n.text, pdH = PdI18n.html;

  var computerId = new URLSearchParams(location.search).get('computer') || '';
  if (!/^[a-f0-9]{64}$/.test(computerId)) { computerId = ''; }
  if (computerId && /^#(?:me|settings)(?:\/|$)/.test(location.hash)) {
    location.replace(computerURL('', location.hash.slice(1)));
    return;
  }
  var P = computerId ? '/admin/computers/' + computerId : '/admin/p';
  var localHost = null, computerError = '', computerConnected = false;
  var settingsScrollUntil = 0, settingsRefreshTimer = 0;
  var app = document.getElementById('app');
  var modalRoot = document.getElementById('modal-root');
  var AGENT = { claude: 'Claude Code', codex: 'Codex', pi: 'Pi', dsh: 'DSH', agy: 'Antigravity' };
  var SETTINGS = [
    ['overview', pdT('概览'), 'layout-grid', pdT('运行状态、异地连接与 AI 工具'), 'pd-av-doc', '运行 端口 访问地址 证书指纹 局域网 Tailscale 分流 AI 工具'],
    ['workspaces', pdT('权限'), 'key-round', pdT('工作区目录与读写权限'), 'pd-av-folder', '工作区 目录 路径 读写 只读 添加'],
    ['devices', pdT('配对'), 'smartphone', pdT('手机与电脑配对'), 'pd-av-phone', '配对 二维码 扫码 在线 设备 电脑 吊销 移除'],
    ['transfer', pdT('传输'), 'arrow-up-down', pdT('收件目录、传输控制与后台通知'), 'pd-av-assistant', '收件目录 暂停 传输 通知 ntfy Bark 推送'],
    ['security', pdT('安全'), 'shield', pdT('功能开关、远程控制与操作记录'), 'pd-av-term', 'Agent 终端 文件编辑 远程控制 鼠标 键盘 窗口 熄屏 快捷键 辅助功能 操作记录 审计 空闲'],
    ['appearance', pdT('外观'), 'palette', pdT('风格主题、字号、窗口透明度、头像与语言'), 'pd-av-ai', '风格 主题 明暗 深色 浅色 字号 缩放 放大 缩小 大小 窗口 透明度 不透明度 头像 字体 Markdown 语言'],
    ['documentAI', pdT('AI 配置'), 'sparkles', pdT('模型接口、文档问答与纯 AI 对话'), 'pd-av-ai', 'AI 模型 接口 密钥 CC Switch 文档问答 对话'],
    ['annotation', pdT('AI 增强阅读'), 'book-open', pdT('侧重模式、批注密度与自动生成'), 'pd-av-doc', 'AI 增强阅读 批注 侧重模式 提示词 密度 自动生成 双击'],
    ['about', pdT('关于'), 'info', pdT('版本、数据目录与服务控制'), 'pd-av-term', '版本 数据目录 退出 服务']
  ];

  /* ---------- 基础工具 ---------- */

  /** esc：转义 HTML */
  function esc(s) {
    return String(s == null ? '' : s).replace(/[&<>"']/g, function (c) {
      return { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c];
    });
  }

  /** errText：把任何错误对象或文字转换成用户能看懂的提示 */
  function errText(err, fallback) {
    return PdI18n.error(err) || fallback || pdT('网络不太稳定，请稍后重试');
  }

  /** api：调用接口，失败时抛出带提示文字的错误 */
  function api(method, path, body) {
    return PdI18n.fetch(path, {
      method: method,
      headers: body ? { 'Content-Type': 'application/json' } : {},
      body: body ? JSON.stringify(body) : undefined,
      credentials: 'same-origin'
    }).then(function (res) {
      return res.text().then(function (t) {
        var data = null;
        try { data = t ? JSON.parse(t) : null; } catch (e) { data = null; }
        if (!res.ok) { var err = new Error(PdI18n.error(data && data.message) || pdT('操作失败')); err.code = data && data.code; throw err; }
        return data;
      });
    }).catch(function (err) {
      if (err && err.code) { throw err; }
      throw new Error(errText(err, pdT('操作失败')));
    });
  }

  /** friendlyConnectError：把底层网络异常换成用户能看懂的提示 */
  function friendlyConnectError(msg) {
    var raw = String(msg || '').trim();
    if (!raw) { return ''; }
    var localized = PdI18n.error(raw);
    if (localized !== raw) { return localized; }
    if (/内部错误|network is unreachable|connection (reset|refused|timed out)|deadline exceeded|i\/o timeout|dial tcp|tls handshake|EOF|context canceled|timed? ?out/i.test(raw)) {
      return pdT('网络不太稳定，暂时连不上电脑，请稍后重试');
    }
    return raw;
  }

  /** uploadForm：以表单上传文件 */
  function uploadForm(url, files) {
    var fd = new FormData();
    files.forEach(function (f) { fd.append('file', f, f.name); });
    return PdI18n.fetch(url, { method: 'POST', body: fd, credentials: 'same-origin' }).then(function (res) {
      return res.json().catch(function () { return null; }).then(function (data) {
        if (!res.ok) { throw new Error(PdI18n.error(data && data.message) || pdT('上传失败')); }
        return data;
      });
    }).catch(function (err) {
      throw new Error(errText(err, pdT('上传失败')));
    });
  }

  var toastTimer = null;
  function toast(msg) {
    var el = document.getElementById('toast');
    el.textContent = PdI18n.error(msg) || String(msg == null ? '' : msg);
    el.classList.add('show');
    clearTimeout(toastTimer);
    toastTimer = setTimeout(function () { el.classList.remove('show'); }, 1800);
  }

  /** store：本机偏好（未读数、已删除的消息、外观），读写失败时忽略 */
  function load(key, def) {
    if (computerId && /^(pd\.(unread|hidden|hiddenSessions|draft|docScroll|preset\.|fileSource)|pd\.logSnap\.)/.test(key)) {
      key = 'peer.' + computerId + '.' + key;
    }
    try { var v = localStorage.getItem(key); return v ? JSON.parse(v) : def; } catch (e) { return def; }
  }
  function save(key, v) {
    if (computerId && /^(pd\.(unread|hidden|hiddenSessions|draft|docScroll|preset\.|fileSource)|pd\.logSnap\.)/.test(key)) {
      key = 'peer.' + computerId + '.' + key;
    }
    try { localStorage.setItem(key, JSON.stringify(v)); } catch (e) { /* 无痕模式等情况不保存 */ }
  }

  /** copyText：复制到剪贴板 */
  function copyText(text) {
    var val = String(text == null ? '' : text);
    var done = function () { toast(pdT('已复制')); };
    if (navigator.clipboard && navigator.clipboard.writeText) {
      navigator.clipboard.writeText(val).then(done, function () { copyFallback(val); done(); });
    } else {
      copyFallback(val);
      done();
    }
  }
  function copyFallback(text) {
    var ta = document.createElement('textarea');
    ta.value = text;
    ta.setAttribute('readonly', '');
    ta.style.position = 'fixed';
    ta.style.left = '-9999px';
    ta.style.top = '0';
    ta.style.opacity = '0';
    document.body.appendChild(ta);
    ta.focus({ preventScroll: true });
    ta.select();
    try { ta.setSelectionRange(0, ta.value.length); } catch (_) {}
    try { document.execCommand('copy'); } catch (e) { /* 忽略 */ }
    ta.remove();
  }

  function promptHistoryItems(sid) {
    if (sid === 'assistant') { return []; }
    var log = logs[sid];
    if (!log || !log.loaded) { return []; }
    return log.events.reduce(function (items, event) {
      var data = event.data || {};
      if (sid !== 'assistant' && event.type === 'msg.user' && !data.queued && data.text && data.text.trim()) { items.push(data.text); }
      return items;
    }, []);
  }
  function renderPromptHistory() {
    var el = document.getElementById('prompt-history');
    if (!el) { return; }
    if (promptHistory.sid !== route().sid || !promptHistory.items.length) { el.hidden = true; el.innerHTML = ''; return; }
    el.hidden = false;
    var total = promptHistory.items.length + 1;
    el.innerHTML = '<span class="pd-prompt-history-count">' + esc(pdT(promptHistory.index === promptHistory.items.length ? '空白输入' : '历史提示词')) + ' ' + (promptHistory.index === promptHistory.items.length ? total : promptHistory.index + 1) + ' / ' + total + '</span>' +
      '<button type="button" class="pd-prompt-history-btn" data-act="prompt-history-prev" title="' + esc(pdT('上一条历史提示词')) + '" aria-label="' + esc(pdT('上一条历史提示词')) + '">' + icon('chevron-up', 14) + '</button>' +
      '<button type="button" class="pd-prompt-history-btn" data-act="prompt-history-next" title="' + esc(pdT('下一条；越过最新一条恢复草稿')) + '" aria-label="' + esc(pdT('下一条；越过最新一条恢复草稿')) + '">' + icon('chevron-down', 14) + '</button>' +
      '<button type="button" class="pd-prompt-history-exit" data-act="prompt-history-exit">' + esc(pdT('返回草稿')) + '</button>';
  }
  function exitPromptHistory(restoreDraft) {
    var input = document.getElementById('input');
    if (restoreDraft && input && promptHistory.sid === route().sid) { input.value = promptHistory.draft; }
    if (input) { saveDraft(route().sid, input.value); }
    promptHistory = { sid: '', items: [], index: 0, draft: '' };
    syncSend();
    autoGrow(input);
    renderCmds();
    renderPromptHistory();
  }
  function movePromptHistory(direction) {
    var input = document.getElementById('input'), sid = route().sid;
    if (!input || !sid || !session(sid)) { return false; }
    if (promptHistory.sid !== sid) {
      if (direction > 0) { return false; }
      var items = promptHistoryItems(sid);
      if (!items.length) { return false; }
      promptHistory = { sid: sid, items: items, index: items.length, draft: input.value };
    }
    if (promptHistory.index === promptHistory.items.length && direction > 0) { exitPromptHistory(false); return true; }
    var next = promptHistory.index + direction;
    if (promptHistory.index === promptHistory.items.length && direction < 0) { next = promptHistory.items.length - 1; }
    if (next >= promptHistory.items.length) {
      promptHistory.index = promptHistory.items.length;
      input.value = '';
      saveDraft(sid, '');
      syncSend();
      autoGrow(input);
      renderCmds();
      renderPromptHistory();
      return true;
    }
    promptHistory.index = Math.max(0, next);
    input.value = promptHistory.items[promptHistory.index] || '';
    saveDraft(sid, input.value);
    syncSend();
    autoGrow(input);
    renderCmds();
    renderPromptHistory();
    return true;
  }
  function insertTextIntoInput(input, text) {
    if (!input) { return; }
    input.focus();
    var start = input.selectionStart == null ? input.value.length : input.selectionStart;
    var end = input.selectionEnd == null ? start : input.selectionEnd;
    input.setRangeText(text, start, end, 'end');
    input.dispatchEvent(new Event('input', { bubbles: true }));
    autoGrow(input);
  }
  function pasteIntoInput(input) {
    if (!input) { return; }
    var fallback = function () {
      input.focus();
      try {
        if (document.execCommand && document.execCommand('paste')) { return; }
      } catch (e) { /* 忽略 */ }
      toast(pdT('无法读取剪贴板，请使用系统粘贴快捷键'));
    };
    if (!navigator.clipboard || !navigator.clipboard.readText) {
      fallback();
      return;
    }
    navigator.clipboard.readText().then(function (text) {
      insertTextIntoInput(input, text);
    }).catch(fallback);
  }

  function pad(n) { return String(n).padStart(2, '0'); }
  /** fmtTime：固定为中文 24 小时制 */
  function fmtTime(ms) {
    var d = new Date(ms);
    return d.getFullYear() + '-' + pad(d.getMonth() + 1) + '-' + pad(d.getDate()) + ' ' + pad(d.getHours()) + ':' + pad(d.getMinutes()) + ':' + pad(d.getSeconds());
  }
  /** listTime：会话列表时间（今天显示时分，昨天显示「昨天」，其余显示月/日） */
  function listTime(ms) {
    if (!ms) { return ''; }
    var d = new Date(ms), now = new Date();
    if (d.toDateString() === now.toDateString()) { return pad(d.getHours()) + ':' + pad(d.getMinutes()); }
    var y = new Date(now); y.setDate(now.getDate() - 1);
    if (d.toDateString() === y.toDateString()) { return pdT('昨天'); }
    return d.getFullYear() === now.getFullYear() ? (d.getMonth() + 1) + '/' + d.getDate() : d.getFullYear() % 100 + '/' + (d.getMonth() + 1) + '/' + d.getDate();
  }
  /** chatTime：聊天中的时间分隔 */
  function chatTime(ms) {
    var d = new Date(ms), now = new Date();
    var hm = pad(d.getHours()) + ':' + pad(d.getMinutes());
    if (d.toDateString() === now.toDateString()) { return hm; }
    var y = new Date(now); y.setDate(now.getDate() - 1);
    if (d.toDateString() === y.toDateString()) { return pdT('昨天 ') + hm; }
    return d.toLocaleDateString(document.documentElement.lang, { month: 'short', day: 'numeric' }) + ' ' + hm;
  }
  function fmtSize(n) {
    if (!n && n !== 0) { return ''; }
    if (n < 1024) { return n + ' B'; }
    if (n < 1048576) { return (n / 1024).toFixed(1) + ' K'; }
    if (n < 1073741824) { return (n / 1048576).toFixed(1) + ' M'; }
    return (n / 1073741824).toFixed(2) + ' G';
  }
  function isImage(name) { return /\.(png|jpe?g|gif|webp|bmp|svg)$/i.test(name || ''); }
  function oneLine(s, n) {
    var t = String(s || '').replace(/\s+/g, ' ').trim();
    return t.length > n ? t.slice(0, n) + '…' : t;
  }

  /* ---------- 外观 ---------- */
  function applyTheme() {
    var t = load('pd.theme', 'system');
    if (window.PDX && PDX.applyStyle) { PDX.applyStyle(); }
    if (t === 'system') { document.documentElement.removeAttribute('data-theme'); } else { document.documentElement.setAttribute('data-theme', t); }
  }
  applyTheme();

  var markdownFamilies = {
    sans: 'PocketDeskSansSC',
    serif: 'PocketDeskSerifSC',
    wenkai: 'PocketDeskWenKaiTC'
  };
  function applyMarkdownFont() {
    var id = load('pd.markdownFont', 'sans');
    if (!markdownFamilies[id]) { id = 'sans'; }
    document.documentElement.dataset.markdownFont = id;
    document.documentElement.style.setProperty('--pd-markdown-font', '"' + markdownFamilies[id] + '"');
  }
  applyMarkdownFont();

  /* ---------- Markdown 与数学公式 ---------- */

  var TEX_SYMS = {
    times: '×', div: '÷', cdot: '·', pm: '±', mp: '∓', ge: '≥', geq: '≥', le: '≤', leq: '≤',
    ne: '≠', neq: '≠', approx: '≈', sim: '∼', simeq: '≃', equiv: '≡', propto: '∝',
    infty: '∞', partial: '∂', nabla: '∇', sum: '∑', prod: '∏', int: '∫', oint: '∮',
    lfloor: '⌊', rfloor: '⌋', lceil: '⌈', rceil: '⌉', langle: '⟨', rangle: '⟩',
    alpha: 'α', beta: 'β', gamma: 'γ', delta: 'δ', epsilon: 'ε', varepsilon: 'ε',
    zeta: 'ζ', eta: 'η', theta: 'θ', vartheta: 'ϑ', iota: 'ι', kappa: 'κ', lambda: 'λ',
    mu: 'μ', nu: 'ν', xi: 'ξ', pi: 'π', rho: 'ρ', sigma: 'σ', tau: 'τ', upsilon: 'υ',
    phi: 'φ', varphi: 'φ', chi: 'χ', psi: 'ψ', omega: 'ω',
    Gamma: 'Γ', Delta: 'Δ', Theta: 'Θ', Lambda: 'Λ', Xi: 'Ξ', Pi: 'Π', Sigma: 'Σ',
    Upsilon: 'Υ', Phi: 'Φ', Psi: 'Ψ', Omega: 'Ω',
    'in': '∈', notin: '∉', subset: '⊂', subseteq: '⊆', supset: '⊃', supseteq: '⊇',
    cup: '∪', cap: '∩', setminus: '∖', emptyset: '∅', varnothing: '∅',
    forall: '∀', exists: '∃', neg: '¬', land: '∧', lor: '∨',
    to: '→', gets: '←', rightarrow: '→', leftarrow: '←', leftrightarrow: '↔',
    Rightarrow: '⇒', Leftarrow: '⇐', Leftrightarrow: '⇔', implies: '⇒', iff: '⇔',
    therefore: '∴', because: '∵', cdots: '⋯', ldots: '…', vdots: '⋮', ddots: '⋱',
    angle: '∠', triangle: '△', perp: '⊥', parallel: '∥', circ: '∘', degree: '°',
    left: '', right: ''
  };
  var TEX_CMD_SET = Object.assign({}, TEX_SYMS, {
    sqrt: 1, frac: 1, dfrac: 1, tfrac: 1, cfrac: 1, binom: 1, lim: 1, log: 1, ln: 1, lg: 1,
    sin: 1, cos: 1, tan: 1, cot: 1, sec: 1, csc: 1, arcsin: 1, arccos: 1, arctan: 1, exp: 1,
    max: 1, min: 1, sup: 1, inf: 1, arg: 1, det: 1, dim: 1, gcd: 1,
    vec: 1, hat: 1, bar: 1, tilde: 1, dot: 1, ddot: 1, overline: 1, underline: 1, boxed: 1,
    text: 1, mathrm: 1, mathbf: 1, mathit: 1, mathcal: 1, mathbb: 1
  });

  function readBraceArg(s, pos) {
    while (pos < s.length && (s[pos] === ' ' || s[pos] === '\t')) { pos++; }
    if (pos >= s.length) { return { text: '', next: pos }; }
    if (s[pos] !== '{') {
      if (s[pos] === '\\') {
        var cm = /^\\([A-Za-z]+|.)/.exec(s.slice(pos));
        if (cm) { return { text: cm[0], next: pos + cm[0].length }; }
      }
      return { text: s[pos], next: pos + 1 };
    }
    var depth = 0, i = pos;
    while (i < s.length) {
      if (s[i] === '\\' && i + 1 < s.length) { i += 2; continue; }
      if (s[i] === '{') { depth++; }
      else if (s[i] === '}') { depth--; if (depth === 0) { return { text: s.slice(pos + 1, i), next: i + 1 }; } }
      i++;
    }
    return { text: s.slice(pos + 1), next: s.length };
  }

  function texFragToHtml(src) {
    var out = '', i = 0;
    while (i < src.length) {
      var ch = src[i];
      if (ch === '\\') {
        var cm = /^\\([A-Za-z]+)/.exec(src.slice(i));
        if (cm) {
          var name = cm[1];
          i += cm[0].length;
          if (name === 'sqrt') {
            if (src[i] === '[') {
              var rb = src.indexOf(']', i + 1);
              if (rb > i) { out += '<sup>' + texFragToHtml(src.slice(i + 1, rb)) + '</sup>'; i = rb + 1; }
            }
            var a = readBraceArg(src, i); i = a.next;
            out += '<span class="pd-math-sqrt"><span class="pd-math-rad">√</span><span class="pd-math-radbar">' + texFragToHtml(a.text) + '</span></span>';
          } else if (name === 'frac' || name === 'dfrac' || name === 'tfrac' || name === 'cfrac') {
            var num = readBraceArg(src, i); i = num.next;
            var den = readBraceArg(src, i); i = den.next;
            out += '<span class="pd-math-frac"><span class="pd-math-num">' + texFragToHtml(num.text) + '</span><span class="pd-math-den">' + texFragToHtml(den.text) + '</span></span>';
          } else if (name === 'overline' || name === 'bar') {
            var ov = readBraceArg(src, i); i = ov.next;
            out += '<span style="text-decoration:overline">' + texFragToHtml(ov.text) + '</span>';
          } else if (name === 'text' || name === 'mathrm' || name === 'mathbf' || name === 'mathit' || name === 'mathcal' || name === 'mathbb') {
            var tx = readBraceArg(src, i); i = tx.next;
            out += '<span class="pd-math-rm">' + esc(tx.text) + '</span>';
          } else if (name in TEX_SYMS) {
            out += TEX_SYMS[name];
          } else if (TEX_CMD_SET[name]) {
            out += '<span class="pd-math-rm">' + esc(name) + '</span>';
          } else {
            out += esc(cm[0]);
          }
          continue;
        }
        if (i + 1 < src.length) {
          out += src[i + 1] === ' ' || src[i + 1] === ',' || src[i + 1] === ';' ? ' ' : esc(src[i + 1]);
          i += 2;
          continue;
        }
      }
      if (ch === '^' || ch === '_') {
        var tag = ch === '^' ? 'sup' : 'sub';
        var arg = readBraceArg(src, i + 1);
        i = arg.next;
        out += '<' + tag + '>' + texFragToHtml(arg.text) + '</' + tag + '>';
        continue;
      }
      if (ch === '{' || ch === '}') { i++; continue; }
      out += esc(ch);
      i++;
    }
    return out;
  }

  function texToHtml(tex, block) {
    var html = texFragToHtml(String(tex || '').trim());
    return block ? ('<div class="pd-math-block"><span class="pd-math">' + html + '</span></div>') : ('<span class="pd-math">' + html + '</span>');
  }

  function wrapBareTexJs(seg) {
    if (seg.indexOf('\\') < 0) { return seg; }
    var out = '', cur = 0;
    var re = /\\([A-Za-z]+)/g;
    var isLet = function (c) { return (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z'); };
    var isDig = function (c) { return c >= '0' && c <= '9'; };
    var isSp = function (c) { return c === ' ' || c === '\t'; };
    var isPunc = function (c) { return '+-*/=^_<>()[]|.,:\'%!'.indexOf(c) >= 0; };
    while (cur < seg.length) {
      re.lastIndex = cur;
      var m = re.exec(seg);
      if (!m) { out += seg.slice(cur); break; }
      if (!TEX_CMD_SET[m[1]]) {
        out += seg.slice(cur, m.index + m[0].length);
        cur = m.index + m[0].length;
        continue;
      }
      var s = m.index;
      while (s > cur) {
        var pr = s;
        while (pr > cur && isSp(seg[pr - 1])) { pr--; }
        if (pr <= cur) { break; }
        var pv = seg[pr - 1];
        if (pv === '}') {
          var d = 0, j = pr - 1, bs = pr;
          while (j >= cur) {
            var es = j > cur && seg[j - 1] === '\\';
            if (!es) {
              if (seg[j] === '}') { d++; }
              else if (seg[j] === '{') {
                d--;
                if (d === 0) {
                  var k = j; while (k > cur && isLet(seg[k - 1])) { k--; }
                  bs = (k > cur && seg[k - 1] === '\\') ? (k - 1) : j;
                  break;
                }
              }
            }
            j--;
          }
          if (bs < pr) { s = bs; continue; }
          break;
        }
        if (isDig(pv)) { while (pr > cur && (isDig(seg[pr - 1]) || seg[pr - 1] === '.')) { pr--; } s = pr; continue; }
        if (isLet(pv)) {
          var w = pr - 1; while (w > cur && isLet(seg[w - 1])) { w--; }
          if (w > cur && seg[w - 1] === '\\' && TEX_CMD_SET[seg.slice(w, pr)]) { s = w - 1; continue; }
          if (pr - w === 1 && (w === cur || !isLet(seg[w - 1]))) { s = w; continue; }
          break;
        }
        if (isPunc(pv)) { s = pr - 1; continue; }
        break;
      }
      var e = m.index + m[0].length;
      while (e < seg.length && seg[e] === '{') { e = readBraceArg(seg, e).next; }
      while (e < seg.length) {
        var pf = e;
        while (pf < seg.length && isSp(seg[pf])) { pf++; }
        if (pf >= seg.length) { break; }
        var ch = seg[pf];
        if (ch === '\\') {
          var cm2 = /^\\([A-Za-z]+)/.exec(seg.slice(pf));
          if (cm2 && TEX_CMD_SET[cm2[1]]) {
            e = pf + cm2[0].length;
            while (e < seg.length && seg[e] === '{') { e = readBraceArg(seg, e).next; }
            continue;
          }
          break;
        }
        if (ch === '{') { e = readBraceArg(seg, pf).next; continue; }
        if (isDig(ch)) { e = pf + 1; while (e < seg.length && (isDig(seg[e]) || seg[e] === '.')) { e++; } continue; }
        if (isLet(ch)) {
          var w2 = pf + 1; while (w2 < seg.length && isLet(seg[w2])) { w2++; }
          if (w2 - pf === 1) { e = w2; continue; }
          break;
        }
        if (isPunc(ch)) { e = pf + 1; continue; }
        break;
      }
      while (s < m.index && (isSp(seg[s]) || ',.:;)]'.indexOf(seg[s]) >= 0)) { s++; }
      while (e > m.index && (isSp(seg[e - 1]) || ',.:;(['.indexOf(seg[e - 1]) >= 0)) { e--; }
      var pb = 0, bb = 0;
      for (var t = s; t < e; t++) {
        if (seg[t] === '(') { pb++; } else if (seg[t] === ')') { pb--; }
        if (seg[t] === '[') { bb++; } else if (seg[t] === ']') { bb--; }
      }
      while (pb < 0 && e > m.index && seg[e - 1] === ')') { e--; pb++; }
      while (bb < 0 && e > m.index && seg[e - 1] === ']') { e--; bb++; }
      while (pb > 0 && s < m.index && seg[s] === '(') { s++; pb--; }
      while (bb > 0 && s < m.index && seg[s] === '[') { s++; bb--; }
      out += seg.slice(cur, s) + texToHtml(seg.slice(s, e), false);
      cur = e;
    }
    return out;
  }

  var mdImgPrefsCache = null;

  function loadMdImgPrefs() {
    if (!mdImgPrefsCache) {
      mdImgPrefsCache = load('pd.mdImgPrefs', {});
      if (!mdImgPrefsCache || typeof mdImgPrefsCache !== 'object') { mdImgPrefsCache = {}; }
    }
    return mdImgPrefsCache;
  }

  function saveMdImgPref(key, patch) {
    if (!key) { return; }
    var prefs = loadMdImgPrefs();
    var cur = prefs[key] && typeof prefs[key] === 'object' ? Object.assign({}, prefs[key]) : {};
    Object.assign(cur, patch);
    if (cur.a !== 'center' && cur.a !== 'right') { delete cur.a; }
    if (!(cur.w >= 20 && cur.w <= 100)) { delete cur.w; }
    if (!cur.a && !cur.w) { delete prefs[key]; } else { prefs[key] = cur; }
    var keys = Object.keys(prefs);
    if (keys.length > 500) {
      for (var i = 0; i < keys.length - 500; i++) { delete prefs[keys[i]]; }
    }
    save('pd.mdImgPrefs', prefs);
  }

  function resolveMdImgSrc(rawUrl, ctx) {
    var u = String(rawUrl || '').trim();
    if (!u) { return ''; }
    if (/^https?:\/\//i.test(u) || /^data:image\//i.test(u)) { return u; }
    if (/^[a-zA-Z][a-zA-Z0-9+.-]*:/.test(u)) { return ''; }
    if (!ctx || !ctx.ws) { return ''; }
    var clean = u.split('#')[0].split('?')[0];
    try { clean = decodeURIComponent(clean); } catch (_) {}
    var dir = ctx.file && ctx.file.indexOf('/') >= 0 ? ctx.file.slice(0, ctx.file.lastIndexOf('/')) : (ctx.dir || '');
    var parts = (clean.charAt(0) === '/' ? [] : (dir ? dir.split('/') : [])).concat(clean.split('/'));
    var out = [];
    for (var i = 0; i < parts.length; i++) {
      var p = parts[i];
      if (!p || p === '.') { continue; }
      if (p === '..') { if (out.length) { out.pop(); } } else { out.push(p); }
    }
    var rel = out.join('/');
    return rel ? (documentBase(ctx.ws) + '/file' + documentQuery(rel)) : '';
  }

  function mdImgHtml(rawUrl, alt, ctx, defaultAlign) {
    var src = resolveMdImgSrc(rawUrl, ctx);
    var occMap = (ctx && ctx.occ) || {};
    var occ = occMap[rawUrl] || 0;
    occMap[rawUrl] = occ + 1;
    var key = ((ctx && ctx.ws) || 'chat') + '::' + ((ctx && ctx.file) || 'msg') + '::' + rawUrl + '#' + occ;
    var pref = loadMdImgPrefs()[key] || {};
    var align = pref.a || (defaultAlign === 'center' || defaultAlign === 'right' ? defaultAlign : 'left');
    var widthPct = (pref.w >= 20 && pref.w <= 100) ? Math.round(pref.w) : null;
    var label = alt || rawUrl.split('/').pop().split('?')[0] || pdT('图片');
    if (!src) {
      return '<span class="pd-md-img" data-align="' + align + '"><span class="pd-md-img-broken">' + icon('image-off', 16) + '<span>' + esc(label) + '</span></span></span>';
    }
    var boxStyle = widthPct ? ' style="width:' + widthPct + '%"' : '';
    var sizeText = widthPct ? (widthPct + '%') : pdT('自适应');
    var bar = '<span class="pd-md-img-bar">' +
      '<button type="button" class="' + (align === 'left' ? 'active' : '') + '" data-act="md-img-align" data-align="left" title="' + esc(pdT('左对齐')) + '" aria-label="' + esc(pdT('左对齐')) + '">' + icon('text-align-start', 13) + '</button>' +
      '<button type="button" class="' + (align === 'center' ? 'active' : '') + '" data-act="md-img-align" data-align="center" title="' + esc(pdT('居中')) + '" aria-label="' + esc(pdT('居中')) + '">' + icon('align-center', 13) + '</button>' +
      '<button type="button" class="' + (align === 'right' ? 'active' : '') + '" data-act="md-img-align" data-align="right" title="' + esc(pdT('右对齐')) + '" aria-label="' + esc(pdT('右对齐')) + '">' + icon('align-right', 13) + '</button>' +
      '<span class="pd-md-img-sep"></span>' +
      '<button type="button" data-act="md-img-size" data-d="-10" title="' + esc(pdT('缩小')) + '" aria-label="' + esc(pdT('缩小')) + '">' + icon('minus', 13) + '</button>' +
      '<button type="button" data-act="md-img-reset" title="' + esc(pdT('还原尺寸')) + '">' + esc(sizeText) + '</button>' +
      '<button type="button" data-act="md-img-size" data-d="10" title="' + esc(pdT('放大')) + '" aria-label="' + esc(pdT('放大')) + '">' + icon('plus', 13) + '</button>' +
      '<span class="pd-md-img-sep"></span>' +
      '<button type="button" data-act="md-img-zoom" title="' + esc(pdT('放大查看')) + '" aria-label="' + esc(pdT('放大查看')) + '">' + icon('maximize', 13) + '</button>' +
      '</span>';
    return '<span class="pd-md-img" data-align="' + align + '" data-img-key="' + esc(key) + '" data-img-name="' + esc(label) + '">' +
      '<span class="pd-md-img-box"' + boxStyle + '>' + bar +
      '<img src="' + esc(src) + '" alt="' + esc(alt) + '" data-act="md-img-zoom" loading="lazy" onerror="this.hidden=true;var b=this.parentElement.querySelector(\'.pd-md-img-broken\');if(b)b.hidden=false;">' +
      '<span class="pd-md-img-broken" hidden>' + icon('image-off', 16) + '<span>' + esc(label) + '</span></span>' +
      '<span class="pd-md-img-handle" title="' + esc(pdT('拖动调整尺寸')) + '"></span>' +
      '</span></span>';
  }

  /** inline：行内格式（先提取代码、LaTeX 公式与图片再转义排版） */
  function inline(src, ctx) {
    var codes = [], maths = [], imgs = [], s = String(src || '');
    s = s.replace(/`([^`]+)`/g, function (_, c) { codes.push(esc(c)); return '\u0000' + (codes.length - 1) + '\u0000'; });
    s = s.replace(/!\[([^\]]*)\]\(\s*(?:<([^>\n]+)>|([^\s)]+(?:\([^\s)]*\)[^\s)]*)*))(?:\s+(?:"[^"]*"|'[^']*'))?\s*\)/g, function (_, alt, u1, u2) {
      imgs.push(mdImgHtml(u1 || u2 || '', alt || '', ctx));
      return '\u0002' + (imgs.length - 1) + '\u0002';
    });
    s = s.replace(/<img\b([^>]*?)\/?>/gi, function (_, attrs) {
      var srcM = /\bsrc\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))/i.exec(attrs);
      if (!srcM) { return ''; }
      var altM = /\balt\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))/i.exec(attrs);
      var alignM = /\balign\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))/i.exec(attrs);
      var rawSrc = srcM[1] || srcM[2] || srcM[3] || '';
      var rawAlt = (altM && (altM[1] || altM[2] || altM[3])) || '';
      var rawAlign = ((alignM && (alignM[1] || alignM[2] || alignM[3])) || '').toLowerCase();
      imgs.push(mdImgHtml(rawSrc, rawAlt, ctx, rawAlign));
      return '\u0002' + (imgs.length - 1) + '\u0002';
    });
    s = s.replace(/\$\$([\s\S]+?)\$\$|\\\[([\s\S]+?)\\\]|\\\(([^\n]+?)\\\)|\$(?!\s)([^\$\n]*?[^\s\\])\$(?!\d)/g, function (_, b1, b2, i1, i2) {
      var isBlk = b1 !== undefined || b2 !== undefined;
      maths.push(texToHtml(b1 !== undefined ? b1 : (b2 !== undefined ? b2 : (i1 !== undefined ? i1 : i2)), isBlk));
      return '\u0001' + (maths.length - 1) + '\u0001';
    });
    if (s.indexOf('\\') >= 0) {
      s = s.replace(/([^\u0000\u0001\u0002]+)/g, function (seg) {
        return wrapBareTexJs(seg).replace(/(<div class="pd-math-block">[\s\S]*?<\/div>|<span class="pd-math">[\s\S]*?<\/span>)/g, function (h) {
          maths.push(h);
          return '\u0001' + (maths.length - 1) + '\u0001';
        });
      });
    }
    s = esc(s)
      .replace(/\*\*\*(.+?)\*\*\*/g, '<strong><em>$1</em></strong>')
      .replace(/\*\*(.+?)\*\*/g, '<strong>$1</strong>')
      .replace(/(^|[^\w])__([^_\n]+?)__(?=[^\w]|$)/g, '$1<strong>$2</strong>')
      .replace(/(^|[^*])\*([^*\s][^*]*)\*/g, '$1<em>$2</em>')
      .replace(/~~([^~]+)~~/g, '<del>$1</del>')
      .replace(/\[([^\]]+)\]\((https?:\/\/[^)\s]+)\)/g, '<a href="$2" target="_blank" rel="noreferrer">$1</a>');
    s = s.replace(/\u0002(\d+)\u0002/g, function (_, i) { return imgs[+i]; });
    s = s.replace(/\u0001(\d+)\u0001/g, function (_, i) { return maths[+i]; });
    return s.replace(/\u0000(\d+)\u0000/g, function (_, i) { return '<code>' + codes[+i] + '</code>'; });
  }

  var mermaidCache = {}, mermaidLoad = null, mermaidTimer = 0, mermaidZoom = {};

  /** mermaidStyle：图表的缩放样式，1 倍时按窗口宽度自适应，其他倍数按图表原始宽度缩放 */
  function mermaidStyle(code, svg) {
    var z = mermaidZoom[code] || 1, w = /viewBox="[\d.\-]+ [\d.\-]+ ([\d.]+)/.exec(svg || '');
    return z === 1 || !w ? '' : ' data-z="1" style="--w:' + w[1] + 'px;--z:' + z + '"';
  }

  /** mermaidStep：放大、缩小或还原，倍数保存在图表代码上，聊天刷新后仍保持 */
  function mermaidStep(box, how) {
    var el = box.querySelector('.pd-mermaid'), code = el.dataset.code, svg = el.innerHTML;
    var z = how === 'reset' ? 1 : Math.min(6, Math.max(0.25, (mermaidZoom[code] || 1) * (how === 'in' ? 1.25 : 0.8)));
    mermaidZoom[code] = Math.round(z * 100) / 100;
    var w = /viewBox="[\d.\-]+ [\d.\-]+ ([\d.]+)/.exec(svg);
    if (mermaidZoom[code] === 1 || !w) { el.removeAttribute('data-z'); el.style.removeProperty('--w'); el.style.removeProperty('--z'); }
    else { el.dataset.z = '1'; el.style.setProperty('--w', w[1] + 'px'); el.style.setProperty('--z', mermaidZoom[code]); }
    var pct = box.querySelector('[data-act="mm-zoom"][data-d="reset"]');
    if (pct) { pct.textContent = Math.round(mermaidZoom[code] * 100) + '%'; }
  }

  /** mermaidDark：当前是否深色主题 */
  function mermaidDark() {
    var t = document.documentElement.dataset.theme;
    return t ? t === 'dark' : !!(window.matchMedia && matchMedia('(prefers-color-scheme: dark)').matches);
  }

  /** mermaidBlock：图表块；画好的直接给出，没画好的先显示代码，稍后统一绘制 */
  function mermaidBlock(code) {
    var svg = mermaidCache[(mermaidDark() ? 'd' : 'l') + code];
    var z = mermaidZoom[code] || 1;
    var bar = pdH('<div class="pd-code-bar"><span>图表</span><span><button class="pd-icon-btn" data-act="mm-zoom" data-d="out" title="缩小" aria-label="缩小">') + icon('zoom-out', 14) + '</button>' +
      pdH('<button class="pd-link" data-act="mm-zoom" data-d="reset" title="还原" aria-label="还原缩放">') + Math.round(z * 100) + '%</button>' +
      pdH('<button class="pd-icon-btn" data-act="mm-zoom" data-d="in" title="放大" aria-label="放大">') + icon('zoom-in', 14) + '</button>' +
      pdH('<button class="pd-icon-btn" data-act="save-img" data-kind="mermaid" title="下载图片" aria-label="下载图片">') + icon('download', 14) + '</button></span></div>';
    if (svg) { return '<div class="pd-code pd-mermaid-box">' + bar + '<div class="pd-mermaid" data-code="' + esc(code) + '"' + mermaidStyle(code, svg) + '>' + svg + '</div></div>'; }
    clearTimeout(mermaidTimer);
    mermaidTimer = setTimeout(mermaidScan, 400);
    return '<div class="pd-code pd-mermaid-box">' + bar + '<div class="pd-mermaid pd-mermaid-todo" data-code="' + esc(code) + '"><pre>' + esc(code) + '</pre></div></div>';
  }

  /** mermaidPng：把图表画成 PNG（导出时改用不含网页元素的文字标签，避免画布被浏览器锁定） */
  function mermaidPng(code) {
    var dark = mermaidDark();
    mermaid.initialize({ startOnLoad: false, theme: dark ? 'dark' : 'default', securityLevel: 'strict', htmlLabels: false, flowchart: { htmlLabels: false } });
    return mermaid.render('mx' + Date.now(), code).then(function (r) {
      var el = new DOMParser().parseFromString(r.svg, 'image/svg+xml').documentElement;
      var vb = (el.getAttribute('viewBox') || '').split(/[\s,]+/).map(Number);
      var w = vb[2] || parseFloat(el.getAttribute('width')) || 800, h = vb[3] || parseFloat(el.getAttribute('height')) || 600;
      el.setAttribute('width', w);
      el.setAttribute('height', h);
      el.removeAttribute('style');
      return new Promise(function (ok, no) {
        var img = new Image();
        img.onload = function () {
          var k = Math.min(3, 4096 / Math.max(w, h)), c = document.createElement('canvas');
          c.width = Math.ceil(w * k);
          c.height = Math.ceil(h * k);
          var g = c.getContext('2d');
          g.fillStyle = dark ? '#1c1c1e' : '#ffffff';
          g.fillRect(0, 0, c.width, c.height);
          g.drawImage(img, 0, 0, c.width, c.height);
          c.toBlob(function (b) { b ? ok(b) : no(new Error(pdT('生成图片失败'))); }, 'image/png');
        };
        img.onerror = function () { no(new Error(pdT('生成图片失败'))); };
        img.src = 'data:image/svg+xml;charset=utf-8,' + encodeURIComponent(new XMLSerializer().serializeToString(el));
      });
    }).then(function (b) {
      document.querySelectorAll('[id^="dmx"]').forEach(function (x) { x.remove(); });
      return b;
    });
  }

  /** codePng：把代码画成 PNG */
  function codePng(text) {
    var dark = mermaidDark(), k = 2, font = '13px ui-monospace, Menlo, Consolas, "PingFang SC", "Microsoft YaHei", monospace';
    var lines = text.replace(/\t/g, '    ').split('\n');
    if (lines.length > 800) { lines = lines.slice(0, 800).concat(['…']); }
    var m = document.createElement('canvas').getContext('2d');
    m.font = font;
    var w = Math.min(2400, Math.ceil(Math.max.apply(null, lines.map(function (l) { return m.measureText(l).width; }))) + 32), h = lines.length * 20 + 32;
    var c = document.createElement('canvas');
    c.width = w * k;
    c.height = h * k;
    var g = c.getContext('2d');
    g.scale(k, k);
    g.fillStyle = dark ? '#1f1f1f' : '#f2f2f2';
    g.fillRect(0, 0, w, h);
    g.fillStyle = dark ? '#d4d4d4' : '#24292f';
    g.font = font;
    g.textBaseline = 'top';
    lines.forEach(function (l, i) { g.fillText(l, 16, 16 + i * 20 + 3); });
    return new Promise(function (ok, no) { c.toBlob(function (b) { b ? ok(b) : no(new Error(pdT('生成图片失败'))); }, 'image/png'); });
  }

  /** saveImage：生成图片并存到电脑的「下载」文件夹 */
  function saveImage(btn) {
    var box = btn.closest('.pd-code');
    var make;
    if (btn.dataset.kind === 'mermaid') {
      var code = box.querySelector('.pd-mermaid').dataset.code;
      make = function () {
        return (mermaidLoad || (mermaidLoad = new Promise(function (ok, no) {
          var sc = document.createElement('script');
          sc.src = '/admin/mermaid.min.js';
          sc.onload = ok;
          sc.onerror = function () { mermaidLoad = null; no(new Error(pdT('图表组件加载失败'))); };
          document.head.appendChild(sc);
        }))).then(function () { return mermaidPng(code); });
      };
    } else {
      make = function () { return codePng(box.querySelector('code').textContent); };
    }
    toast(pdT('正在生成图片…'));
    make().then(function (blob) {
      var name = (btn.dataset.kind === 'mermaid' ? pdT('图表') : pdT('代码')) + '-' + new Date().toISOString().slice(0, 19).replace(/[-:T]/g, '');
      return PdI18n.fetch('/admin/api/save-image?name=' + encodeURIComponent(name), { method: 'POST', body: blob, credentials: 'same-origin' }).then(function (res) {
        if (res.ok) { toast(pdT('已保存到「下载」文件夹')); return; }
        return res.json().catch(function () { return null; }).then(function (d) { throw new Error(PdI18n.error(d && d.message) || pdT('保存失败')); });
      });
    }).catch(function (er) { toast(er.message); });
  }

  /** mermaidScan：按需加载绘图库，把待画的图表画出来；语法有误的保留原代码 */
  function mermaidScan() {
    var todo = document.querySelectorAll('.pd-mermaid-todo');
    if (!todo.length) { return; }
    mermaidLoad = mermaidLoad || new Promise(function (ok, no) {
      var sc = document.createElement('script');
      sc.src = '/admin/mermaid.min.js';
      sc.onload = ok;
      sc.onerror = function () { mermaidLoad = null; no(new Error(pdT('图表组件加载失败'))); };
      document.head.appendChild(sc);
    });
    mermaidLoad.then(function () {
      var dark = mermaidDark();
      mermaid.initialize({ startOnLoad: false, theme: dark ? 'dark' : 'default', securityLevel: 'strict' });
      return Array.prototype.reduce.call(todo, function (chain, el, i) {
        return chain.then(function () {
          var code = el.dataset.code;
          return mermaid.render('mm' + Date.now() + '_' + i, code).then(function (r) {
            mermaidCache[(dark ? 'd' : 'l') + code] = r.svg;
            if (el.isConnected) {
              var box = el.closest ? el.closest('#msgs') : null;
              var boxBot = box ? (box.scrollHeight - box.scrollTop - box.clientHeight < 48) : false;
              var anchor = box && !boxBot ? captureScrollAnchor(box) : null;
              el.classList.remove('pd-mermaid-todo');
              el.innerHTML = r.svg;
              var st = mermaidStyle(code, r.svg), zw = /--w:([^;]+);--z:([^"]+)"/.exec(st);
              if (zw) { el.dataset.z = '1'; el.style.setProperty('--w', zw[1]); el.style.setProperty('--z', zw[2]); }
              if (box && boxBot) { box.scrollTop = box.scrollHeight; } else if (anchor) { restoreScrollAnchor(box, anchor); }
            }
          }, function () {
            document.querySelectorAll('[id^="dmm"]').forEach(function (x) { x.remove(); });
            el.classList.remove('pd-mermaid-todo');
          });
        });
      }, Promise.resolve());
    }).catch(function () {});
  }

  /** md：把 Agent 回复或文档的 Markdown 转为 HTML（标题、列表、引用、表格、代码块、图片） */
  function md(src, ctx) {
    var renderCtx = ctx ? Object.assign({}, ctx, { occ: ctx.occ || {} }) : { occ: {} };
    var lines = String(src || '').replace(/\r\n?/g, '\n').split('\n');
    var out = [], i = 0, para = [];
    function inl(t) { return inline(t, renderCtx); }
    function flush() { if (para.length) { out.push('<p>' + para.map(inl).join('<br>') + '</p>'); para = []; } }
    while (i < lines.length) {
      var l = lines[i];
      var fence = /^\s*```\s*([\w+-]*)/.exec(l);
      if (fence) {
        flush();
        var code = [];
        i++;
        while (i < lines.length && !/^\s*```/.test(lines[i])) { code.push(lines[i]); i++; }
        i++;
        if (/^mermaid$/i.test(fence[1])) { out.push(mermaidBlock(code.join('\n'))); continue; }
        var langLow = (fence[1] || '').trim().toLowerCase();
        var rawCode = code.join('\n');
        var isHtmlBlock = langLow === 'html' || langLow === 'htm' || langLow === 'svg' ||
          (!langLow && /^\s*(<!doctype\s+html|<html[\s>]|<svg[\s>])/i.test(rawCode));
        var htmlBtn = isHtmlBlock ? ('<button class="pd-icon-btn" data-act="preview-html" title="' + esc(pdT('实时渲染预览')) + '" aria-label="' + esc(pdT('实时渲染预览')) + '">' + icon('eye', 14) + '</button>') : '';
        var wrapBtn = '<button class="pd-icon-btn" data-act="wrap-code" title="' + esc(pdT('自动换行')) + '" aria-label="' + esc(pdT('自动换行')) + '">' + icon('text-align-start', 14) + '</button>';
        out.push('<div class="pd-code"><div class="pd-code-bar"><span>' + esc(fence[1] || pdT('代码')) + '</span><span>' + htmlBtn + wrapBtn + pdH('<button class="pd-icon-btn" data-act="save-img" data-kind="code" title="保存为图片" aria-label="保存为图片">') + icon('image', 14) + pdH('</button><button class="pd-icon-btn" data-act="copy-code" title="复制代码" aria-label="复制代码">') + icon('copy', 14) + '</button></span></div><pre><code>' + esc(rawCode) + '</code></pre></div>');
        continue;
      }
      var h = /^(#{1,6})\s+(.*)$/.exec(l);
      if (h) { flush(); var lv = Math.min(h[1].length, 4); out.push('<h' + lv + '>' + inl(h[2]) + '</h' + lv + '>'); i++; continue; }
      var dm = /^\s*(\$\$|\\\[)(.*)$/.exec(l);
      if (dm) {
        var endTok = dm[1] === '$$' ? '$$' : '\\]';
        var rest = dm[2];
        var endIdx = rest.indexOf(endTok);
        if (endIdx >= 0 && rest.slice(endIdx + endTok.length).trim() === '') {
          flush();
          out.push(texToHtml(rest.slice(0, endIdx), true));
          i++;
          continue;
        }
        if (rest.trim() === '') {
          flush();
          var mb = [];
          i++;
          while (i < lines.length && lines[i].trim() !== endTok) { mb.push(lines[i]); i++; }
          if (i < lines.length) { i++; }
          out.push(texToHtml(mb.join('\n'), true));
          continue;
        }
      }
      if (/^\s*(---|\*\*\*|___)\s*$/.test(l)) { flush(); out.push('<hr>'); i++; continue; }
      if (/^\s*>/.test(l)) {
        flush();
        var q = [];
        while (i < lines.length && /^\s*>/.test(lines[i])) { q.push(lines[i].replace(/^\s*>\s?/, '')); i++; }
        out.push('<blockquote>' + md(q.join('\n'), renderCtx) + '</blockquote>');
        continue;
      }
      if (/^\s*\|.*\|\s*$/.test(l) && i + 1 < lines.length && /^\s*\|?\s*:?-{2,}/.test(lines[i + 1])) {
        flush();
        var cells = function (row) { return row.trim().replace(/^\||\|$/g, '').split('|').map(function (c) { return c.trim(); }); };
        var head = cells(l);
        i += 2;
        var rows = [];
        while (i < lines.length && /^\s*\|.*\|\s*$/.test(lines[i])) { rows.push(cells(lines[i])); i++; }
        out.push('<table><tr>' + head.map(function (c) { return '<th>' + inl(c) + '</th>'; }).join('') + '</tr>' +
          rows.map(function (r) { return '<tr>' + r.map(function (c) { return '<td>' + inl(c) + '</td>'; }).join('') + '</tr>'; }).join('') + '</table>');
        continue;
      }
      var li = /^(\s*)([-*+]|\d+\.)\s+(.*)$/.exec(l);
      if (li) {
        flush();
        var ordered = /\d/.test(li[2]);
        var items = [];
        while (i < lines.length) {
          var m = /^(\s*)([-*+]|\d+\.)\s+(.*)$/.exec(lines[i]);
          if (!m) {
            if (/^\s{2,}\S/.test(lines[i]) && items.length) { items[items.length - 1] += '\n' + lines[i].trim(); i++; continue; }
            break;
          }
          items.push(m[3]);
          i++;
        }
        out.push((ordered ? '<ol>' : '<ul>') + items.map(function (t) {
          var task = /^\[( |x|X)\]\s+(.*)$/.exec(t);
          return '<li>' + (task ? (task[1] === ' ' ? '☐ ' : '☑ ') + inl(task[2]) : inl(t).replace(/\n/g, '<br>')) + '</li>';
        }).join('') + (ordered ? '</ol>' : '</ul>'));
        continue;
      }
      if (!l.trim()) { flush(); i++; continue; }
      para.push(l);
      i++;
    }
    flush();
    return out.join('');
  }

  /* ---------- 头像 ---------- */
  var TILE_SVG = {
    folder: 'tile-folder.svg',
    document: 'tile-document.svg',
    assistant: 'tile-assistant.svg',
    ai: 'tile-ai.svg',
    terminal: 'tile-terminal.svg',
    phone: 'tile-phone.svg',
    host: 'tile-host.svg',
    image: 'tile-image.svg',
    file: 'tile-file.svg',
    clip: 'tile-clip.svg',
    fav: 'tile-fav.svg',
    prompt: 'tile-prompt.svg'
  };
  var ICON_TO_TILE = {
    'folder': 'folder',
    'image': 'image',
    'file': 'file',
    'clipboard-paste': 'clip',
    'star': 'fav',
    'message-square-text': 'prompt'
  };
  function avatarHtml(kind, small) {
    var cls = 'pd-avatar' + (small ? ' pd-avatar-s' : '');
    // 头像设置（含「我」）优先；没有时再画精致图标
    var custom = (AGENT[kind] || kind === 'host') ? PDX.avatarHtml(kind, small) : '';
    if (custom) { return custom; }
    if (AGENT[kind]) { return '<div class="' + cls + '"><img alt="" src="/admin/avatars/' + kind + '.svg"></div>'; }
    if (TILE_SVG[kind]) { return '<div class="' + cls + ' pd-av-badge"><img alt="" src="/admin/avatars/' + TILE_SVG[kind] + '"></div>'; }
    var sz = small ? 15 : 17;
    return '<div class="' + cls + ' pd-av-tile pd-av-bot">' + icon('bot', sz) + '</div>';
  }
  function tileHtml(name, color) {
    var tk = ICON_TO_TILE[name];
    if (tk && TILE_SVG[tk]) {
      return '<span class="pd-tile-svg"><img alt="" src="/admin/avatars/' + TILE_SVG[tk] + '"></span>';
    }
    return '<span class="pd-tile" style="background:' + color + '">' + icon(name, 15) + '</span>';
  }

  /* ---------- 状态 ---------- */
  var host = null;               // 电脑端状态（设置页用）
  var peerPhones = {};
  var sessions = [];             // 会话列表，与手机端相同
  var logs = {};                 // 会话 ID → { events, last, loaded }
  var unread = load('pd.unread', {});
  var hidden = load('pd.hidden', {});
  var hiddenSess = load('pd.hiddenSessions', {});   // 只在电脑端删除的会话，手机端不受影响
  var query = '';
  var wsQuery = '';
  var settingsQuery = '';
  var selMode = false, selected = {};   // 批量清理：是否在多选、已勾选的会话
  var pending = [];              // 当前会话待发送的附件 { name, path }
  var promptHistory = { sid: '', items: [], index: 0, draft: '' };
  var providerNames = {};        // 供应商 ID → 名称（标题栏显示）
  var shownRequests = {};
  var pairInfo = null, pairTimer = null, pairBaseline = null, wsSig = '';
  var docCollapsed = load('pd.docCollapsed', true);
  var docFullscreen = false;
  var winMode = 'desktop';
  try {
    if (typeof window.pdWinSetMode === 'function' && sessionStorage.getItem('pd.winMode') === 'phone') { winMode = 'phone'; }
  } catch (_) {}
  var winTop = false;
  var winOpacity = Math.max(35, Math.min(100, parseInt(load('pd.opacity', 100), 10) || 100));
  var FONT_SCALE_MIN = 65, FONT_SCALE_MAX = 200;
  var fontScale = Math.max(FONT_SCALE_MIN, Math.min(FONT_SCALE_MAX, parseInt(load('pd.fontScale', 100), 10) || 100));
  var winTransitionUntil = 0;

  function applyWinOpacity(pct, skipSave) {
    var v = Math.max(35, Math.min(100, parseInt(pct, 10) || 100));
    winOpacity = v;
    if (!skipSave) { save('pd.opacity', v); }
    if (typeof window.pdWinSetOpacity === 'function') {
      window.pdWinSetOpacity(v / 100);
      app.style.opacity = '';
    } else {
      app.style.opacity = v < 100 ? String(v / 100) : '';
    }
    var lbl = document.getElementById('win-opacity-val');
    if (lbl) { lbl.textContent = v + '%'; }
    var rng = document.getElementById('win-opacity');
    if (rng && rng.value !== String(v)) { rng.value = String(v); }
  }

  function applyFontScale(pct, skipSave) {
    var v = Math.max(FONT_SCALE_MIN, Math.min(FONT_SCALE_MAX, parseInt(pct, 10) || 100));
    fontScale = v;
    if (!skipSave) { save('pd.fontScale', v); }
    document.documentElement.style.setProperty('--pd-font-scale', (v / 100).toFixed(2));
    if (window.PDX && PDX.setFontScale) { PDX.setFontScale(v / 100); }
    var lbl = document.getElementById('app-font-scale-val');
    if (lbl) { lbl.textContent = v + '%'; }
    var rng = document.getElementById('app-font-scale');
    if (rng && rng.value !== String(v)) { rng.value = String(v); }
    var presets = document.querySelectorAll('[data-act="font-scale-set"]');
    for (var i = 0; i < presets.length; i++) {
      presets[i].classList.toggle('active', parseInt(presets[i].dataset.val, 10) === v);
    }
  }

  /** route：#chat/会话、#files、#settings/分区、#pair */
  function route() {
    var h = location.hash.replace(/^#/, '');
    if (computerId && h === 'control') { return { page: 'control' }; }
    if (h === 'me' || (computerId && h === 'pair')) { return { page: 'settings', section: 'overview' }; }
    if (h === 'discover') { return { page: 'discover' }; }
    if (h === 'transfer') { return { page: 'chat', sid: 'assistant', transfer: true }; }
    if (h === 'pair') { return { page: 'pair' }; }
    var m = /^settings(?:\/(\w+))?$/.exec(h);
    if (m) { return { page: 'settings', section: m[1] || 'overview', secExplicit: !!m[1] }; }
    if (h === 'phone' || h === 'files') { return { page: 'phone' }; }
    var phoneMatch = /^phone\/([^/]+)$/.exec(h);
    if (phoneMatch) {
      try { return { page: 'phone', phone: decodeURIComponent(phoneMatch[1]) }; } catch (_) {}
    }
    m = /^tools(?:\/(\w+))?$/.exec(h);
    if (m) { return { page: 'tools', sub: m[1] || 'clip', subExplicit: !!m[1] }; }
    m = /^contacts\/?(.*)$/.exec(h);
    if (m) { return { page: 'contacts', id: decodeURIComponent(m[1] || '') }; }
    m = /^doc\/([^/]+)\/([^?]+)(\?ask|\?anno)?$/.exec(h);
    if (m) {
      try { return { page: 'chat', ws: decodeURIComponent(m[1]), file: decodeURIComponent(m[2]), ask: m[3] === '?ask', anno: m[3] === '?anno' }; } catch (_) {}
    }
    m = /^web\/([^/]+)\/(.+)$/.exec(h);
    if (m) {
      try { return { page: 'chat', ws: decodeURIComponent(m[1]), file: decodeURIComponent(m[2]), web: true }; } catch (_) {}
    }
    m = /^chat\/(.+)$/.exec(h);
    return { page: 'chat', sid: m ? decodeURIComponent(m[1]) : '' };
  }

  function session(id) { return sessions.filter(function (s) { return s.id === id; })[0]; }
  function isAgent(s) { return !!AGENT[s.kind]; }

  /** title：列表与标题栏的会话名（与手机端规则一致） */
  function title(s) {
    if (!s) { return ''; }
    if (s.kind === 'assistant') { return pdT('文件传输助手'); }
    if (s.kind === 'ai') {
      var aiT = (s.title || '').trim();
      if (!aiT || aiT === 'AI 对话') { return pdT('AI 对话'); }
      return aiT.indexOf('AI 对话 · ') === 0 ? pdT('AI 对话') + aiT.slice(5) : aiT;
    }
    // 通讯录模板会话的标题新建时就写好了（如「翻译 · Claude Code」），若仍保留中文内置名则按当前语言本地化
    if (s.preset && (s.title || '').trim()) {
      var pt = s.title.trim();
      var builtins = ['翻译', 'OCR 识别', '润色改写', '总结提炼', '代码审查', '提示词优化'];
      for (var bi = 0; bi < builtins.length; bi++) {
        var bp = builtins[bi] + ' · ';
        if (pt.indexOf(bp) === 0) { return pdT(builtins[bi]) + ' · ' + pt.slice(bp.length); }
      }
      return pt;
    }
    var label = AGENT[s.kind] || (s.kind === 'terminal' ? pdT('终端') : s.kind);
    var t = (s.title || '').trim();
    if (!t || t === label) { return s.kind === 'terminal' ? pdT('终端') : label + pdT(' · 新会话'); }
    return t.indexOf(label + ' · ') === 0 ? t : label + ' · ' + t;
  }

  function totalUnread() { return sessions.reduce(function (n, s) { return hiddenSess[s.id] ? n : n + (unread[s.id] || 0); }, 0); }
  /** hideSession：只在电脑端删除会话，同时清掉未读 */
  function hideSession(id) { hiddenSess[id] = true; save('pd.hiddenSessions', hiddenSess); setUnread(id, 0); }
  /** unhideSession：删除过的会话有新消息或被再次打开时重新显示 */
  function unhideSession(id) { if (hiddenSess[id]) { delete hiddenSess[id]; save('pd.hiddenSessions', hiddenSess); } }
  function setUnread(id, n) {
    if (n) { unread[id] = n; } else { delete unread[id]; }
    save('pd.unread', unread);
    var t = totalUnread();
    document.title = (t ? '(' + t + ') ' : '') + 'PocketDesk';
  }

  /** countsUnread：桌面端视角算作新消息的事件（手机发来的也算） */
  function countsUnread(e) {
    var d = e.data || {};
    switch (e.type) {
      case 'msg.done': case 'approval.request': case 'error': case 'msg.peer': case 'relay.file': return true;
      case 'msg.user': return e.session === 'assistant';
      case 'file': return d.direction === 'up' || !!d.relayed;
      default: return false;
    }
  }

  /** summarize：按事件更新列表中的状态与摘要（与手机端规则一致） */
  function summarize(s, e) {
    var d = e.data || {};
    var at = e.createdAt || Date.now();
    s.lastSeq = Math.max(s.lastSeq || 0, e.seq || 0);
    switch (e.type) {
      case 'history.cleared': s.preview = ''; s.updatedAt = at; break;
      case 'state': s.state = d.state; s.updatedAt = at; break;
      case 'msg.user': s.preview = (e.session === 'assistant' ? pdT('手机：') : pdT('你：')) + oneLine(d.text, 60); s.updatedAt = at; break;
      case 'msg.host': s.preview = pdT('电脑：') + oneLine(d.text, 60); s.updatedAt = at; break;
      case 'msg.peer': s.preview = (d.from || pdT('其他设备')) + '：' + oneLine(d.text, 60); s.updatedAt = at; break;
      case 'relay.file': s.preview = (isImage(d.name) ? pdT('[图片] ') : pdT('[文件] ')) + (d.name || ''); s.updatedAt = at; break;
      case 'msg.done': s.preview = oneLine(d.text, 60); s.updatedAt = at; break;
      case 'approval.request': s.preview = pdT('待确认：') + oneLine(d.summary, 50); s.updatedAt = at; break;
      case 'error': s.preview = pdT('出错：') + oneLine(PdI18n.error(d.message), 50); s.updatedAt = at; break;
      case 'diff.summary': s.preview = pdT('已完成：改动了 ') + (d.files || []).length + pdT(' 个文件'); s.updatedAt = at; break;
      case 'file': s.preview = (isImage(d.name) ? pdT('[图片] ') : pdT('[文件] ')) + d.name; s.updatedAt = at; break;
      case 'session.model': s.model = d.model; break;
    }
  }

  var legacyHiddenSynced = false;
  function loadSessions() {
    return api('GET', P + '/api/sessions').then(function (list) {
      sessions = list || [];
      // 升级前只在电脑上删除的会话同步到电脑，手机也会一起隐藏
      if (!legacyHiddenSynced) {
        legacyHiddenSynced = true;
        Object.keys(hiddenSess).forEach(function (id) {
          if (sessions.some(function (s) { return s.id === id; })) {
            api('POST', P + '/api/sessions/' + encodeURIComponent(id) + '/hide').catch(function () {});
          }
        });
      }
      renderList();
      if (route().page === 'chat') { renderHead(); }
    });
  }

  var LOG_SNAP_PREFIX = (computerId ? 'peer.' + computerId + '.' : '') + 'pd.logSnap.', logSnapTimers = {};
  var MAX_LOG_EVENTS = 6000;

  function readLogSnap(id) {
    try {
      var raw = localStorage.getItem(LOG_SNAP_PREFIX + id);
      if (!raw) { return null; }
      var parsed = JSON.parse(raw);
      return parsed && Array.isArray(parsed.events) ? parsed : null;
    } catch (e) { return null; }
  }

  function writeLogSnap(id) {
    var lg = logs[id];
    if (!lg || !lg.events) { return; }
    try {
      var tail = lg.events.slice(-150);
      localStorage.setItem(LOG_SNAP_PREFIX + id, JSON.stringify({ last: lg.last || 0, events: tail }));
    } catch (e) { /* 存储配额满时忽略 */ }
  }

  function scheduleLogSnap(id, immediate) {
    if (!id) { return; }
    clearTimeout(logSnapTimers[id]);
    if (immediate) { writeLogSnap(id); return; }
    logSnapTimers[id] = setTimeout(function () { writeLogSnap(id); }, 250);
  }

  function mergeLogEvents(id, lg, evs) {
    var added = false;
    (evs || []).slice().sort(function (a, b) { return a.seq - b.seq; }).forEach(function (e) {
      if (e.type === 'history.cleared' && e.seq > lg.last) { lg.events = []; }
      if (e.seq > lg.last) { lg.events.push(e); lg.last = e.seq; added = true; }
    });
    if (lg.events.length > MAX_LOG_EVENTS) {
      lg.events = lg.events.slice(-MAX_LOG_EVENTS);
      lg.noMoreBefore = false;
    }
    if (!lg.events.length || lg.events[0].seq <= 1) { lg.noMoreBefore = true; }
    if (added) { scheduleLogSnap(id, true); }
    return added;
  }

  function catchUpLog(id) {
    var lg = logs[id];
    if (!lg || !lg.loaded || lg.catching) { return Promise.resolve(lg); }
    lg.catching = true;
    var url = P + '/api/sessions/' + encodeURIComponent(id) + '/events?after=' + (lg.last || 0) + '&limit=1000';
    return api('GET', url).then(function (evs) {
      lg.catching = false;
      var changed = mergeLogEvents(id, lg, evs);
      if (changed && route().page === 'chat' && route().sid === id) { scheduleChat(); }
      return lg;
    }).catch(function () { lg.catching = false; return lg; });
  }

  /** prependLogEvents：把更早的一页事件插到最前面，保留当前阅读位置 */
  function prependLogEvents(lg, evs) {
    var oldest = lg.events.length ? lg.events[0].seq : Number.MAX_SAFE_INTEGER;
    var add = (evs || []).filter(function (e) { return e.seq < oldest; }).sort(function (a, b) { return a.seq - b.seq; });
    if (!add.length) { lg.noMoreBefore = true; return false; }
    var clears = add.filter(function (e) { return e.type === 'history.cleared'; });
    if (clears.length) {
      var clearSeq = clears[clears.length - 1].seq;
      add = add.filter(function (e) { return e.seq > clearSeq; });
    }
    if (!add.length) { lg.noMoreBefore = true; return false; }
    lg.events = add.concat(lg.events);
    if (lg.events.length > MAX_LOG_EVENTS) { lg.events = lg.events.slice(-MAX_LOG_EVENTS); lg.noMoreBefore = false; }
    if (lg.events[0].seq <= 1) { lg.noMoreBefore = true; }
    return true;
  }

  /** loadEarlierLog：电脑端与手机端一致，滚到顶部或点按钮时向前加载 */
  function loadEarlierLog(id) {
    var lg = logs[id];
    if (!lg || !lg.loaded || lg.loadingEarlier || lg.noMoreBefore || !lg.events.length) { return Promise.resolve(lg); }
    var oldest = lg.events[0].seq;
    if (oldest <= 1) { lg.noMoreBefore = true; return Promise.resolve(lg); }
    lg.loadingEarlier = true;
    return api('GET', P + '/api/sessions/' + encodeURIComponent(id) + '/events?before=' + oldest + '&limit=1000').then(function (evs) {
      lg.loadingEarlier = false;
      if (!evs || !evs.length) { lg.noMoreBefore = true; }
      else { prependLogEvents(lg, evs); }
      if (route().page === 'chat' && route().sid === id) { renderMsgs(false); }
      return lg;
    }).catch(function () { lg.loadingEarlier = false; return lg; });
  }

  /** loadLog：加载会话记录（优先恢复本地快照，再向后端按序号补全全部增量） */
  function loadLog(id) {
    var lg = logs[id] || (logs[id] = { events: [], last: 0, loaded: false });
    if (!lg.loaded) {
      var snap = readLogSnap(id);
      if (snap && snap.events.length) {
        lg.events = snap.events;
        lg.last = snap.last || snap.events[snap.events.length - 1].seq || 0;
        lg.fromCache = true;
      }
    }
    if (lg.loaded && id !== 'assistant' && !lg.fromCache) { return catchUpLog(id); }
    var seen = lg.last;
    var fromSnap = !!lg.fromCache;
    if (fromSnap && lg.loadingRecent) { return Promise.resolve(lg); }
    if (fromSnap) { lg.loadingRecent = true; }
    var query = (lg.last > 0 && id !== 'assistant' && !fromSnap)
      ? ('?after=' + lg.last + '&limit=2000')
      : ('?before=' + Number.MAX_SAFE_INTEGER + '&limit=2000');
    return api('GET', P + '/api/sessions/' + encodeURIComponent(id) + '/events' + query).then(function (evs) {
      if (id === 'assistant' && lg.last === seen) { lg.events = []; lg.last = 0; }
      if (fromSnap) {
        // 本地快照只有最后 150 条：重新取最近 2000 条，和快照尾部合并，避免一刷新就丢历史
        var bySeq = {};
        (evs || []).forEach(function (e) { bySeq[e.seq] = e; });
        (lg.events || []).forEach(function (e) { bySeq[e.seq] = e; });
        var merged = Object.keys(bySeq).map(function (k) { return bySeq[k]; }).sort(function (a, b) { return a.seq - b.seq; });
        var clears = merged.filter(function (e) { return e.type === 'history.cleared'; });
        if (clears.length) { var clearSeq = clears[clears.length - 1].seq; merged = merged.filter(function (e) { return e.seq >= clearSeq; }); }
        lg.events = merged;
        lg.last = merged.length ? merged[merged.length - 1].seq : 0;
        lg.noMoreBefore = !merged.length || merged[0].seq <= 1;
        lg.fillTries = 0;
        lg.fromCache = false;
      } else {
        mergeLogEvents(id, lg, evs);
      }
      lg.loaded = true;
      lg.loadingRecent = false;
      scheduleLogSnap(id, true);
      return lg;
    }).catch(function (e) { lg.loadingRecent = false; throw e; });
  }

  /**
   * buildItems：事件合成聊天条目（与手机端 ChatLog 规则一致）
   *
   * 流式片段合并为一条回复，工具开始与结束合并为一张卡片，审批请求与结果合并。
   */
  function buildItems(events, sessState) {
    var items = [], by = {};
    function add(key, it) { it.at = it.at || 0; items.push(it); if (key) { by[key] = it; } }
    function closeDangling() {
      Object.keys(by).forEach(function (k) {
        var it = by[k];
        if (!it) { return; }
        if (k.indexOf('m:') === 0 && it.streaming) { it.streaming = false; }
        else if (k.indexOf('t:') === 0 && !it.done) { it.done = true; }
        else if (k.indexOf('tool:') === 0 && !it.done) { it.done = true; }
      });
    }
    events.forEach(function (e) {
      var d = e.data || {}, cur;
      var base = { seq: e.seq, at: e.createdAt, seqs: [e.seq] };
      function track(it) { if (it && it.seqs && it.seqs.indexOf(e.seq) < 0) { it.seqs.push(e.seq); } }
      switch (e.type) {
        case 'msg.user':
          // 新一轮开始：之前的回复与思考不再续写（有的 Agent 重启后编号从头开始，避免新回复并进旧气泡）
          if (!d.queued) { Object.keys(by).forEach(function (k) { if (k.indexOf('m:') === 0 || k.indexOf('t:') === 0) { delete by[k]; } }); }
          cur = Object.assign(base, { t: 'user', text: d.text || '', attachments: d.attachments || [], skills: d.skills || [], queued: !!d.queued, cancelled: false, clientId: d.clientId || '', phone: e.session === 'assistant' });
          add(d.queued && d.clientId ? ('q:' + d.clientId) : null, cur);
          break;
        case 'queue.updated':
          cur = d.clientId ? by['q:' + d.clientId] : null;
          if (cur) { cur.text = d.text || ''; track(cur); }
          break;
        case 'queue.removed':
          cur = d.clientId ? by['q:' + d.clientId] : null;
          if (cur) { cur.queued = false; cur.cancelled = true; track(cur); delete by['q:' + d.clientId]; }
          break;
        case 'queue.promoted':
          cur = d.clientId ? by['q:' + d.clientId] : null;
          if (cur) { cur.queued = false; track(cur); delete by['q:' + d.clientId]; }
          break;
        case 'queue.cleared':
          Object.keys(by).forEach(function (k) {
            if (k.indexOf('q:') === 0) { by[k].queued = false; by[k].cancelled = true; delete by[k]; }
          });
          break;
        case 'msg.host':
          add(null, Object.assign(base, { t: 'host', text: d.text || '' }));
          break;
        case 'msg.delta':
          cur = by['m:' + d.id];
          if (cur) { cur.text += d.text || ''; track(cur); } else { add('m:' + d.id, Object.assign(base, { t: 'agent', streamKey: 'm:' + d.id, text: d.text || '', streaming: true })); }
          break;
        case 'msg.done':
          cur = by['m:' + d.id];
          if (cur) { cur.text = d.text || cur.text; cur.streaming = false; track(cur); } else { add('m:' + d.id, Object.assign(base, { t: 'agent', streamKey: 'm:' + d.id, text: d.text || '', streaming: false })); }
          break;
        case 'thinking':
          cur = by['t:' + d.id];
          if (!cur) {
            if (d.done && !d.text) { break; }
            cur = Object.assign(base, { t: 'think', streamKey: 't:' + d.id, text: '', done: false });
            add('t:' + d.id, cur);
          } else { track(cur); }
          if (d.delta) { cur.text += d.text || ''; } else if (d.text) { cur.text = d.text; }
          if (d.done) { cur.done = true; }
          break;
        case 'tool.start':
          cur = by['tool:' + d.id];
          if (cur) {
            track(cur);
            if (d.name) { cur.name = d.name; }
            if (d.kind) { cur.kind = d.kind; }
            if (d.summary) { cur.summary = d.summary; }
            if (d.input && Object.keys(d.input).length) { cur.input = d.input; }
          } else {
            add('tool:' + d.id, Object.assign(base, { t: 'tool', streamKey: 'tool:' + d.id, name: d.name, kind: d.kind, summary: d.summary || d.name, input: d.input || {}, output: '', done: false, error: false }));
          }
          break;
        case 'tool.update':
          cur = by['tool:' + d.id];
          if (cur && typeof d.output === 'string') {
            cur.output = d.delta ? ((cur.output || '') + d.output) : d.output;
            track(cur);
          }
          break;
        case 'tool.end':
          cur = by['tool:' + d.id];
          if (cur) { cur.output = d.output || cur.output || ''; cur.error = !!d.isError; cur.done = true; track(cur); }
          break;
        case 'approval.request':
          add('ap:' + d.id, Object.assign(base, { t: 'approval', id: d.id, tool: d.tool, kind: d.kind, summary: d.summary, input: d.input || {}, status: '' }));
          break;
        case 'approval.done':
          cur = by['ap:' + d.id];
          if (cur) { cur.status = d.status; }
          break;
        case 'diff.summary':
          add(null, Object.assign(base, { t: 'diff', files: d.files || [] }));
          break;
        case 'state':
          if (d.state && d.state !== 'running') { closeDangling(); }
          break;
        case 'error':
          closeDangling();
          add(null, Object.assign(base, { t: 'sys', text: PdI18n.error(d.message), error: true, retryable: !!d.retryable }));
          break;
        case 'system':
          if (d.text) {
            if (String(d.text).indexOf('开始处理优先指令') >= 0) { closeDangling(); }
            add(null, Object.assign(base, { t: 'sys', text: d.text }));
          }
          break;
        case 'file':
        case 'relay.file':
          var isRelayEv = e.type === 'relay.file';
          if (isRelayEv) { closeDangling(); }
          var isUp = !isRelayEv && d.direction === 'up';
          var rId = d.relayId || '';
          var isRelayed = isRelayEv || !!d.relayed || !!rId;
          var rKey = rId ? ('relay:' + rId) : null;
          if (rKey && by[rKey]) {
            cur = by[rKey];
            track(cur);
            if (d.path) { cur.path = d.path; }
            if (d.outboxId) { cur.outboxId = d.outboxId; }
            if (d.sha256) { cur.sha256 = d.sha256; }
            if (d.size) { cur.size = d.size; }
            if (d.outboxId) { cur.status = 'done'; }
            break;
          }
          var dup = null;
          if (!isUp && d.name && d.sha256) {
            var wantSha = String(d.sha256).toLowerCase();
            for (var fi = items.length - 1; fi >= 0; fi--) {
              var cand = items[fi];
              if (cand.t === 'file' && !cand.up && cand.name === d.name && cand.sha256 && String(cand.sha256).toLowerCase() === wantSha && (!d.size || !cand.size || cand.size === d.size)) {
                dup = cand;
                break;
              }
            }
          }
          if (dup && (isRelayed || dup.relayId || !dup.outboxId)) {
            track(dup);
            if (rKey && !by[rKey]) { by[rKey] = dup; }
            if (!dup.outboxId && d.outboxId) { dup.outboxId = d.outboxId; }
            if (!dup.path && d.path) { dup.path = d.path; }
            if (!dup.size && d.size) { dup.size = d.size; }
            if (d.outboxId) { dup.status = 'done'; }
            break;
          }
          add(rKey, Object.assign(base, {
            t: 'file', up: isUp, name: d.name, size: d.size || 0, path: d.path || '',
            outboxId: d.outboxId || '', sha256: d.sha256 || '', relayId: rId,
            status: (isRelayEv || (rId && !d.outboxId)) ? 'pending' : (rId ? 'done' : '')
          }));
          break;
        case 'relay.update':
          cur = by['relay:' + d.relayId];
          if (cur) {
            track(cur);
            cur.status = d.status || cur.status;
            if (d.path) { cur.path = d.path; }
            if (d.outboxId) { cur.outboxId = d.outboxId; }
            if (d.sha256) { cur.sha256 = d.sha256; }
            if (d.size) { cur.size = d.size; }
          }
          break;
        case 'msg.peer':
          closeDangling();
          add(null, Object.assign(base, { t: 'sys', text: (d.from ? d.from + '：' : '') + (d.text || '') }));
          break;
      }
    });
    if (sessState && sessState !== 'running') { closeDangling(); }
    var hid = hidden[events.length && events[0].session] || [];
    return items.filter(function (it) { return hid.indexOf(it.seq) < 0; });
  }

  /* ---------- 实时通道 ---------- */
  var sock = null, sockRetry = 1, refreshTimer = null;

  function connect() {
    if (computerId && !computerConnected) { return; }
    var url = (location.protocol === 'https:' ? 'wss://' : 'ws://') + location.host + P + '/ws';
    var ws;
    try { ws = new WebSocket(url); } catch (e) { return; }
    sock = ws;
    ws.onopen = function () {
      var cursors = {};
      Object.keys(logs).forEach(function (id) { if (logs[id].loaded) { cursors[id] = logs[id].last; } });
      ws.send(JSON.stringify({ type: 'hello', cursors: cursors }));
    };
    ws.onmessage = function (ev) {
      var m;
      try { m = JSON.parse(ev.data); } catch (e) { return; }
      if (m.type === 'ping') { ws.send(JSON.stringify({ type: 'pong' })); return; }
      if (m.type === 'ready') {
        sockRetry = 1;
        if (logs.assistant && logs.assistant.loaded) {
          loadLog('assistant').then(function () { if (route().sid === 'assistant') scheduleChat(); }).catch(function () {});
        }
        var curRoute = route();
        if (curRoute.page === 'chat' && curRoute.sid && curRoute.sid !== 'assistant') {
          catchUpLog(curRoute.sid);
        }
        refreshPins();
        return;
      }
      onEvent(m);
    };
    ws.onclose = function () {
      if (sock !== ws) { return; }
      sock = null;
      if (computerId) { loadHost(); }
      setTimeout(connect, Math.min(sockRetry, 15) * 1000);
      sockRetry *= 2;
    };
  }

  /** onEvent：实时事件更新列表、未读与打开中的聊天 */
  function onEvent(e) {
    if (!e.session) {
      if (e.type === 'session.created' || e.type === 'session.updated') {
        clearTimeout(refreshTimer);
        refreshTimer = setTimeout(loadSessions, 300);
      } else if (e.type === 'session.hidden' && e.data && e.data.id) {
        hideSession(e.data.id);
        clearTimeout(refreshTimer);
        refreshTimer = setTimeout(loadSessions, 300);
        if (route().page === 'chat' && route().sid === e.data.id) { location.hash = 'chat'; }
        renderList();
        renderRail();
      } else if (e.type === 'session.events_deleted' && e.data && e.data.session) {
        var delId = e.data.session, delSeqs = e.data.seqs || [], delLog = logs[delId];
        if (delLog && delLog.events && delSeqs.length) {
          delLog.events = delLog.events.filter(function (ev) { return delSeqs.indexOf(ev.seq) < 0; });
          scheduleLogSnap(delId, true);
          if (route().page === 'chat' && route().sid === delId) { renderMsgs(false); }
        }
      } else if (e.type === 'document.pins') {
        refreshPins();
      } else if (e.type === 'library.changed') {
        PDX.onLibraryChanged(e.data);
      } else if (e.type === 'doc.annotations' && e.data) {
        if (window.PDDocAssist && PDDocAssist.onRemoteAnnotations) { PDDocAssist.onRemoteAnnotations(e.data); }
        if (route().page === 'chat' && route().anno && annoPage && annoPage.ws === e.data.workspaceId && annoPage.file === e.data.path) { loadAnnotationPage(false); }
      } else if (e.type === 'session.preview' && e.data) {
        var s0 = session(e.data.session);
        if (s0) { s0.preview = e.data.preview; renderList(); }
      } else if (e.type === 'control.state' && e.data) {
        if (host) { host.control = e.data; }
        syncControlBanner();
        if (host && route().page === 'settings' && route().section === 'security') { refreshSettings('security'); }
      } else if (e.type === 'assistant.sync' && e.data) {
        if (host && host.config) { host.config.assistantSync = e.data; }
        if (host && route().page === 'settings' && route().section === 'transfer') { refreshSettings('transfer'); }
      } else if (e.type === 'host.status' && e.data && e.data.online && host && !computerId) {
        (host.devices || []).forEach(function (d) { d.online = !!e.data.online[d.id]; });
        updateFilePhones(host.devices);
        if (route().page === 'chat') { renderHead(); }
        if (route().page === 'settings') { refreshSettings(route().section); }
      }
      return;
    }
    var lg = logs[e.session];
    if (lg && lg.loaded) {
      if (e.seq <= lg.last) { return; }
      var gap = lg.last > 0 && e.seq > lg.last + 1;
      if (e.type === 'history.cleared') { lg.events = []; }
      lg.events.push(e);
      lg.last = e.seq;
      if (lg.events.length > MAX_LOG_EVENTS) { lg.events = lg.events.slice(-MAX_LOG_EVENTS); lg.noMoreBefore = false; }
      var termEv = e.type === 'msg.done' || e.type === 'state' || e.type === 'error' || e.type === 'diff.summary' || e.type === 'history.cleared';
      scheduleLogSnap(e.session, termEv);
      if (gap) { catchUpLog(e.session); }
    }
    var s = session(e.session);
    if (!s) { clearTimeout(refreshTimer); refreshTimer = setTimeout(loadSessions, 300); return; }
    summarize(s, e);
    if (e.type === 'diff.summary') {
      browserState.autoPending[e.session] = e.seq;
      scheduleAutoPreview(e.session);
    } else if (e.type === 'state') {
      scheduleAutoPreview(e.session);
    }
    if (e.type === 'history.cleared') { setUnread(e.session, 0); }
    var r = route();
    var viewing = r.page === 'chat' && r.sid === e.session && document.visibilityState === 'visible';
    if (countsUnread(e) && !viewing) { setUnread(e.session, (unread[e.session] || 0) + 1); }
    scheduleList();
    if (r.page === 'chat' && r.sid === e.session) {
      if (e.type === 'msg.delta' || e.type === 'thinking' || e.type === 'tool.update' || e.type === 'msg.done') {
        scheduleStreamPatch(e.session, e);
      } else {
        scheduleChat();
      }
      if (e.type === 'state' || e.type === 'session.model') { renderHead(); }
      if (reviewState.open && reviewState.sid === e.session && !reviewState.customHtml) {
        if (e.type === 'diff.summary' && reviewState.paneMode === 'diff') {
          loadReviewOverview(e.session, true);
        } else if (e.type === 'state' || e.type === 'diff.summary' || e.type === 'usage') {
          loadInspectorData(e.session, true);
        }
      }
    }
  }

  // 流式片段优先增量修补目标节点（避免整页重绘导致闪烁与折叠重置），找不到目标节点时再触发重绘
  var listFrame = 0, chatFrame = 0, chatDeferTimer = 0, chatDirty = false, chatIdleTimer = 0, msgsScrollUntil = 0, streamPatchQueue = {}, streamPatchFrame = 0, openMsgKeys = {}, rawMsgKeys = {};
  function scheduleList() { if (!listFrame) { listFrame = requestAnimationFrame(function () { listFrame = 0; renderList(); renderRail(); }); } }
  function scheduleChat() {
    if (chatFrame) { return; }
    var msgsEl = document.getElementById('msgs');
    var scrollingUp = msgsEl && (msgsEl.scrollHeight - msgsEl.scrollTop - msgsEl.clientHeight >= 48) && Date.now() < msgsScrollUntil;
    if (scrollingUp) {
      chatDirty = true;
      return;
    }
    chatDirty = false;
    chatFrame = requestAnimationFrame(function () { chatFrame = 0; renderMsgs(false); });
  }
  function flushChatAfterScroll() {
    clearTimeout(chatIdleTimer);
    chatIdleTimer = setTimeout(function () {
      chatIdleTimer = 0;
      if (chatDirty && Date.now() >= msgsScrollUntil) { scheduleChat(); }
    }, 140);
  }
  function captureScrollAnchor(el) {
    if (!el || !el.firstElementChild) { return null; }
    var er = el.getBoundingClientRect(), seen = {};
    for (var ch = el.firstElementChild; ch; ch = ch.nextElementSibling) {
      var seq = ch.getAttribute('data-seq') || '';
      var occ = seq ? (seen[seq] = (seen[seq] || 0) + 1) - 1 : 0;
      var cr = ch.getBoundingClientRect();
      if (seq && cr.bottom > er.top + 1) {
        return { seq: seq, occ: occ, topDelta: cr.top - er.top, scrollTop: el.scrollTop };
      }
    }
    return { seq: '', occ: 0, topDelta: 0, scrollTop: el.scrollTop };
  }
  function restoreScrollAnchor(el, anchor) {
    if (!el || !anchor) { return; }
    if (anchor.seq) {
      var list = el.querySelectorAll('[data-seq="' + CSS.escape(anchor.seq) + '"]');
      var target = list[anchor.occ] || list[0];
      if (target) {
        var er = el.getBoundingClientRect(), nr = target.getBoundingClientRect();
        el.scrollTop += (nr.top - er.top) - anchor.topDelta;
        return;
      }
    }
    el.scrollTop = anchor.scrollTop;
  }

  function findStreamItem(sid, skey) {
    var lg = logs[sid];
    if (!lg || !lg.loaded) { return null; }
    var s = session(sid);
    var items = buildItems(lg.events.length ? lg.events : [{ session: sid }], s ? s.state : '');
    for (var i = items.length - 1; i >= 0; i--) {
      if (items[i].streamKey === skey) { return items[i]; }
    }
    return null;
  }

  function scheduleStreamPatch(sid, e) {
    var d = e.data || {};
    var skey = e.type === 'thinking' ? ('t:' + d.id) : (e.type === 'tool.update' ? ('tool:' + d.id) : ('m:' + d.id));
    streamPatchQueue[skey] = { sid: sid, type: e.type, key: skey };
    if (streamPatchFrame) { return; }
    streamPatchFrame = requestAnimationFrame(function () {
      streamPatchFrame = 0;
      var q = streamPatchQueue;
      streamPatchQueue = {};
      var msgsEl = document.getElementById('msgs');
      if (!msgsEl || route().page !== 'chat') { return; }
      var bottom = msgsEl.scrollHeight - msgsEl.scrollTop - msgsEl.clientHeight < 48;
      if (!bottom && Date.now() < msgsScrollUntil) { chatDirty = true; return; }
      var anchor = !bottom ? captureScrollAnchor(msgsEl) : null;
      var needFull = false;
      Object.keys(q).forEach(function (k) {
        var job = q[k];
        if (job.sid !== route().sid) { return; }
        var node = msgsEl.querySelector('[data-stream-key="' + CSS.escape(job.key) + '"]');
        var item = findStreamItem(job.sid, job.key);
        if (!node || !item) { needFull = true; return; }
        var waitRow = msgsEl.querySelector('.pd-waiting-row');
        if (waitRow) { waitRow.remove(); }
        if (item.t === 'agent') {
          var bubble = node.querySelector('.pd-bubble');
          if (bubble && item.streaming) {
            bubble.innerHTML = item.text ? (md(item.text) + ' <span class="pd-stream-cursor">▍</span>') : '<span class="pd-typing" aria-hidden="true"><i></i><i></i><i></i></span>';
            mermaidScan();
          } else { needFull = true; }
        } else if (item.t === 'think') {
          var pre = node.querySelector('pre');
          var sum = node.querySelector('summary > span');
          if (pre) { pre.textContent = item.text || ''; } else { needFull = true; }
          if (sum && item.done) { sum.textContent = pdT('思考过程'); }
          if (item.done) { needFull = true; }
        } else if (item.t === 'tool') {
          var outPre = node.querySelector('.pd-tool-out');
          if (!outPre) {
            var det = node.querySelector('details');
            if (det) {
              outPre = document.createElement('pre');
              outPre.className = 'pd-tool-out';
              det.appendChild(outPre);
            }
          }
          if (outPre) { outPre.textContent = pdT(item.output || ''); } else { needFull = true; }
        }
      });
      if (needFull) { renderMsgs(false); return; }
      if (bottom) { msgsEl.scrollTop = msgsEl.scrollHeight; } else if (anchor) { restoreScrollAnchor(msgsEl, anchor); }
    });
  }

  /** lastUserText：会话里最近一条我发出的文字（换 Agent 处理时带过去） */
  function lastUserText(sid) {
    var lg = logs[sid];
    if (!lg || !lg.loaded) { return ''; }
    var items = buildItems(lg.events.length ? lg.events : [{ session: sid }]);
    for (var i = items.length - 1; i >= 0; i--) { if (items[i].t === 'user' && !items[i].phone && items[i].text) { return items[i].text; } }
    return '';
  }

  /** redrawMain：重绘当前内容区；搜索框里正在输入时保住焦点与光标 */
  function redrawMain(keepFocus) {
    var id = keepFocus && document.activeElement ? document.activeElement.id : '', pos = id ? document.activeElement.selectionStart : 0;
    renderMain();
    if (id) { var el = document.getElementById(id); if (el) { el.focus(); try { el.setSelectionRange(pos, pos); } catch (er) { /* 不是文字框 */ } } }
  }

  function isPhoneLayout() {
    if (Date.now() < winTransitionUntil) { return winMode === 'phone'; }
    return winMode === 'phone' || window.innerWidth <= 560;
  }
  function isDetailRoute(r) {
    if (r.page === 'control') { return true; }
    if (r.page === 'chat') { return !!(r.sid || r.file); }
    if (r.page === 'contacts') { return !!r.id; }
    if (r.page === 'tools') { return !!r.subExplicit; }
    if (r.page === 'settings') { return !!r.secExplicit; }
    if (r.page === 'phone') { return !!(r.phone || ph.from === 'chat' || ph.picked); }
    if (r.page === 'discover') { return !!ph.picked; }
    return false;
  }
  function phoneBackHtml(go) {
    return '<button class="pd-icon-btn" data-back="' + esc(go) + '" title="' + esc(pdT('返回')) + '" aria-label="' + esc(pdT('返回')) + '">' + icon('chevron-left', 18) + '</button>';
  }
  var navStack = [];
  var navLastHash = location.hash || '#chat';
  var navSkippingPush = false;

  function goBack(go) {
    if (go === '@back') {
      var prev = navStack.pop();
      if (!prev) { prev = 'chat'; }
      if (prev === navLastHash) { prev = navStack.pop() || 'chat'; }
      navSkippingPush = true;
      location.hash = prev.replace(/^#/, '');
      return;
    }
    if (go === 'discover') {
      ph.from = '';
      ph.picked = false;
      if (location.hash === '#discover') {
        syncShellClass();
        renderList();
        renderMain();
      } else {
        location.hash = 'discover';
      }
      return;
    }
    location.hash = go;
  }
  function discoveryListRows(r) {
    var groups = [
      [['phone','folder-open','文件','浏览其他设备的工作区','blue'],['transfer','arrow-up-down','传输','文件传输助手','green']],
      [['tools/clip','clipboard-paste','剪切板','文字、图片、文件中转','indigo'],['tools/fav','star','收藏夹','聊天里存下来的内容','amber'],['tools/prompt','message-square-text','提示词','常用提示词，聊天时一点即用','blue']],
      [[computerId?'control':'devices','mouse-pointer-click','电脑遥控','控制鼠标、键盘和窗口','teal']]
    ];
    if (!computerId) { groups[2].push(['screenshot','monitor','截取电脑屏幕','截图发到文件传输助手','indigo']); }
    return groups.map(function (items, index) {
      var heading = index === 0 ? '常用' : index === 1 ? '工具' : '电脑';
      return '<div class="pd-list-sec">' + esc(pdT(heading)) + '</div>' + items.map(function (item) {
        var action = item[0] === 'screenshot' ? 'data-act="discover-screenshot"' :
          item[0] === 'devices' ? 'data-go="settings/devices"' : 'data-go="' + item[0] + '"';
        var active = (r.page === 'discover' && item[0] === 'phone') ||
          (r.page === 'tools' && item[0] === 'tools/' + r.sub) || (r.page === 'control' && item[0] === 'control');
        return '<button class="pd-row' + (active ? ' active' : '') + '" ' + action + '>' +
          '<span class="pd-row-avatar">' + tileHtml(item[1], 'var(--pd-tile-' + item[4] + ')') + '</span>' +
          '<span class="pd-row-main"><span class="pd-row-line"><span class="pd-row-title">' + esc(pdT(item[2])) +
          '</span></span><span class="pd-row-sub">' + esc(pdT(item[3])) + '</span></span></button>';
      }).join('');
    }).join('');
  }

  function renderWindowTools() {
    var tools = document.getElementById('window-tools');
    if (!tools) { return; }
    var phone = isPhoneLayout();
    var modeLabel = phone ? pdT('切换电脑端尺寸') : pdT('切换手机端尺寸');
    var topLabel = winTop ? pdT('取消置顶窗口') : pdT('置顶窗口');
    var pairLabel = pdT('快速配对');
    var active = document.activeElement && document.activeElement.dataset.act;
    tools.innerHTML = '<button class="pd-window-btn" data-act="win-mode" title="' + esc(modeLabel) + '" aria-label="' + esc(modeLabel) + '">' + icon(phone ? 'monitor' : 'smartphone', 17) + '</button>' +
      (computerId ? '' : '<button class="pd-window-btn" data-act="pair-quick" title="' + esc(pairLabel) + '" aria-label="' + esc(pairLabel) + '">' + icon('qr-code', 17) + '</button>') +
      (typeof window.pdWinSetTop === 'function' ? '<button class="pd-window-btn" data-act="win-top" aria-pressed="' + winTop + '" title="' + esc(topLabel) + '" aria-label="' + esc(topLabel) + '">' + icon(winTop ? 'pin-off' : 'pin', 17) + '</button>' : '');
    if (active === 'win-mode' || active === 'win-top' || active === 'pair-quick') { tools.querySelector('[data-act="' + active + '"]')?.focus({ preventScroll: true }); }
  }

  PDDocAssist.init({
    api: api, toast: toast, esc: esc, icon: icon, md: md, mermaidScan: mermaidScan, load: load, save: save,
    isImage: isImage, documentActive: documentActive, documentBase: documentBase, documentQuery: documentQuery, documentURL: documentURL,
    documentView: function () { return documentView; },
    docCurrentHeadingIndex: docCurrentHeadingIndex, docOutlineItemsHtml: docOutlineItemsHtml,
    docJumpHeading: docJumpHeading,
    annotationConfig: annotationFromHost,
    saveAnnotationConfig: function (cfg) {
      return api('PUT', P + '/api/document-ai/annotation', cfg).then(function (res) {
        if (host && host.config) {
          host.config.documentAI = host.config.documentAI || {};
          host.config.documentAI.annotation = res.annotation || cfg;
        }
        return res;
      });
    },
    buildDocQuestionItem: buildDocQuestionItem, startDocQuestionTurn: startDocQuestionTurn,
    runDocument: runDocument, loadDocumentHistory: loadDocumentHistory
  });
  PDX.init({
    base: P, computer: !!computerId, pickRemoteFolder: remoteFolderPicker, fontScale: function () { return fontScale / 100; },
    api: api, toast: toast, esc: esc, icon: icon, modal: modal, closeModal: closeModal, confirmBox: confirmBox, copyText: copyText, load: load, save: save,
    popMenu: popMenu, fmtSize: fmtSize, listTime: listTime, oneLine: oneLine, tile: tileHtml, avatarHtml: avatarHtml, title: title, modalRoot: modalRoot,
    host: function () { return host; }, reloadHost: loadHost, sessions: function () { return sessions; }, session: session, route: route, lastUserText: lastUserText,
    phoneBackHtml: phoneBackHtml, isPhoneLayout: isPhoneLayout,
    go: function (h) { location.hash = h; },
    redrawMain: redrawMain, redrawList: function () { renderList(); },
    redrawAll: function () { renderRail(); renderList(); renderMain(); },
    onCreated: function (s) { sessions.push(s); unhideSession(s.id); location.hash = 'chat/' + encodeURIComponent(s.id); },
    removeSession: function (id) { sessions = sessions.filter(function (x) { return x.id !== id; }); location.hash = 'chat'; }
  });

  /* ---------- 整体布局 ---------- */

  function syncShellClass() {
    var r = route();
    var phone = isPhoneLayout();
    var detail = phone && isDetailRoute(r);
    document.body.classList.toggle('pd-phone-mode', phone);
    document.body.classList.toggle('pd-phone-detail', detail);
    document.body.classList.toggle('pd-remote-control', r.page === 'control');
    document.body.classList.toggle('pd-doc-fullscreen', !phone && r.page === 'chat' && !!r.file && !r.ask && !!docFullscreen);
    var shell = app.querySelector('.pd-shell');
    if (shell) {
      shell.classList.toggle('pd-doc-collapsed', !phone && r.page === 'chat' && !!r.file && !!docCollapsed);
    }
  }

  function toggleDocFullscreen(next) {
    var target = typeof next === 'boolean' ? next : !docFullscreen;
    if (docFullscreen === target) { return; }
    docFullscreen = target;
    syncShellClass();
    var btn = document.getElementById('doc-fullscreen-btn');
    if (btn) {
      var label = docFullscreen ? pdT('退出全屏') : pdT('全屏');
      btn.classList.toggle('active', docFullscreen);
      btn.setAttribute('aria-pressed', docFullscreen ? 'true' : 'false');
      btn.title = label;
      btn.setAttribute('aria-label', label);
      btn.innerHTML = icon(docFullscreen ? 'minimize' : 'maximize', 16);
    }
    try {
      if (docFullscreen && !document.fullscreenElement && document.documentElement.requestFullscreen) {
        var fp = document.documentElement.requestFullscreen();
        if (fp && fp.catch) { fp.catch(function () {}); }
      } else if (!docFullscreen && document.fullscreenElement && document.exitFullscreen) {
        var ep = document.exitFullscreen();
        if (ep && ep.catch) { ep.catch(function () {}); }
      }
    } catch (_) {}
    setTimeout(function () {
      if (documentView && documentActive(documentView) && window.PDDocAssist && PDDocAssist.onLayoutChange) {
        PDDocAssist.onLayoutChange(documentView);
      }
    }, 80);
  }
  document.addEventListener('fullscreenchange', function () {
    if (!document.fullscreenElement && docFullscreen) { toggleDocFullscreen(false); }
  });

  /**
   * render：按路由绘制三栏
   *
   * 处理流程：
   * 1、配对页单独占满窗口（独立的配对窗口使用）
   * 2、其余为图标栏 + 列表 + 内容，各部分可单独刷新
   */
  function render() {
    saveDocScroll(documentView);
    var r = route();
    // 1、配对
    if (r.page === 'pair') {
      document.body.classList.remove('pd-phone-mode', 'pd-phone-detail');
      app.innerHTML = '<div class="pd-pair">' + pairBody() + '</div>';
      return;
    }
    // 2、三栏 + 右侧审查栏 + 模拟手机端底栏
    app.innerHTML = '<div class="pd-windowbar"><div class="pd-window-device" id="device-trigger"></div><div class="pd-window-tools" id="window-tools"></div></div>' + pdH('<div class="pd-shell"><nav class="pd-rail" id="rail"></nav><aside class="pd-list" id="list"></aside><div class="pd-resizer" id="resizer" title="拖动调整宽度"></div><main class="pd-main" id="main"></main><div class="pd-resizer pd-review-resizer" id="review-resizer" title="拖动调整审查栏宽度" hidden></div><aside class="pd-review" id="review-pane" hidden></aside><nav class="pd-mobile-bar" id="mobile-bar"></nav><div class="pd-ctl-banner" id="ctl-banner" hidden></div></div>');
    syncShellClass();
    renderDeviceTrigger();
    renderWindowTools();
    renderRail();
    renderList();
    renderMain();
    syncReviewPanelDOM();
    syncControlBanner();
  }

  function computerURL(id, page) {
    return '/admin/' + (id ? '?computer=' + encodeURIComponent(id) : '') + '#' + (page || 'chat');
  }

  function deviceChoices() {
    var peers = (localHost && localHost.computers) || [];
    var choices = [{ id: '', name: localHost ? localHost.host.name : pdT('本机电脑'), detail: pdT('本机') }];
    peers.forEach(function (peer) {
      choices.push({ id: peer.id, name: peer.name, detail: pdT('远程电脑') });
    });
    if (computerId && !choices.some(function (peer) { return peer.id === computerId; })) {
      choices.push({ id: computerId, name: pdT('远程电脑'), detail: '' });
    }
    function addPhones(list, owner) {
      list.forEach(function (phone) {
        if (!phone.online) { return; }
        choices.push({ id: phone.id, name: phone.name, phone: true, owner: owner, online: phone.online,
          detail: pdT('手机') + ' · ' + pdT('在线') });
      });
    }
    addPhones(activePhones(localHost && localHost.devices), '');
    if (computerId) { addPhones(ph.phones || [], computerId); }
    (localHost && localHost.computers || []).forEach(function (peer) {
      if (peer.id !== computerId) { addPhones(activePhones(peerPhones[peer.id]), peer.id); }
    });
    return choices;
  }

  function selectedDevice(peer) {
    var phone = route().phone;
    return phone ? peer.phone && peer.id === phone && peer.owner === computerId : !peer.phone && peer.id === computerId;
  }

  function refreshPeerPhones() {
    var peers = (localHost && localHost.computers) || [];
    return Promise.all(peers.map(function (peer) {
      return api('GET', '/admin/computers/' + encodeURIComponent(peer.id) + '/api/files/phones')
        .then(function (phones) { peerPhones[peer.id] = activePhones(phones); })
        .catch(function () { peerPhones[peer.id] = peerPhones[peer.id] || []; });
    })).then(function () {
      if (computerId) { updateFilePhones(peerPhones[computerId] || ph.phones || []); }
      renderDeviceTrigger();
    });
  }

  function renderDeviceTrigger() {
    var slot = document.getElementById('device-trigger');
    if (!slot) { return; }
    var phone = route().phone;
    var current = deviceChoices().find(selectedDevice);
    var title = pdT('控制设备') + ' · ' + (current ? current.name : pdT('手机'));
    var status = phone ? (current ? (current.online ? 'connected' : 'offline') : 'pending') :
      computerId ? (computerConnected ? 'connected' : computerError ? 'offline' : 'pending') : '';
    var btn = slot.querySelector('button');
    if (!btn) {
      slot.innerHTML = '<button type="button" class="pd-window-btn pd-device-trigger" data-act="devices-open" aria-haspopup="dialog">' + icon('monitor', 19) + '<span class="pd-device-dot" aria-hidden="true"></span></button>';
      btn = slot.firstElementChild;
    }
    btn.title = title;
    btn.setAttribute('aria-label', title);
    btn.dataset.status = status;
  }

  function openDevicePicker(trigger) {
    var label = pdT('控制设备');
    function fill(dialog) {
      if (!dialog) { return; }
      var rows = deviceChoices().map(function (peer) {
      var selected = selectedDevice(peer);
      var status = selected && peer.phone ? pdT(peer.online ? '在线' : '不在线') :
        selected && peer.id ? (computerConnected ? pdT('已连接') : computerError ? pdT('未连接') : pdT('正在连接…')) : '';
      return '<button type="button" class="pd-device-choice" data-act="device-choose" data-id="' + esc(peer.id) + '"' +
        (peer.phone ? ' data-phone-owner="' + esc(peer.owner) + '"' : '') + ' aria-current="' + selected + '">' +
        '<span class="pd-device-glyph">' + icon(peer.phone ? 'smartphone' : 'monitor', 18) + '</span><span class="pd-device-copy"><strong>' + esc(peer.name) + '</strong>' +
        '<small>' + esc([peer.detail, status].filter(Boolean).join(' · ')) + '</small></span>' +
        (selected ? '<span class="pd-device-check">' + icon('check', 16) + '</span>' : icon('chevron-right', 15)) + '</button>';
      }).join('');
      var list = dialog.querySelector('.pd-device-choices');
      if (list) { list.innerHTML = rows; }
    }
    modal(label, '<div class="pd-device-choices">' + deviceChoices().map(function (peer) {
      var selected = selectedDevice(peer);
      return '<button type="button" class="pd-device-choice" data-act="device-choose" data-id="' + esc(peer.id) + '"' +
        (peer.phone ? ' data-phone-owner="' + esc(peer.owner) + '"' : '') + ' aria-current="' + selected + '">' +
        '<span class="pd-device-glyph">' + icon(peer.phone ? 'smartphone' : 'monitor', 18) + '</span><span class="pd-device-copy"><strong>' + esc(peer.name) + '</strong>' +
        '<small>' + esc(peer.detail) + '</small></span>' + (selected ? '<span class="pd-device-check">' + icon('check', 16) + '</span>' : icon('chevron-right', 15)) + '</button>';
    }).join('') + '</div>', '');
    var dialog = modalRoot.querySelector('.pd-dialog');
    dialog.classList.add('pd-device-picker');
    dialog.parentElement.classList.add('pd-device-overlay');
    modalFocus = trigger;
    (dialog.querySelector('[aria-current="true"]') || dialog.querySelector('.pd-device-choice')).focus({ preventScroll: true });
    refreshPeerPhones().then(function () { fill(dialog); }).catch(function () {});
  }

  function syncControlBanner() {
    var b = document.getElementById('ctl-banner');
    if (!b) { return; }
    var c = host && host.control;
    // macOS 由独立的置顶浮条显示控制状态，页面里不再重复显示
    var mac = /Mac/.test(navigator.platform || '');
    if (computerId || !c || !c.active || mac) {
      b.hidden = true;
      b.innerHTML = '';
      return;
    }
    b.hidden = false;
    var who = esc(c.holderName || pdT('手机'));
    var sub = c.overridePaused ? pdT('检测到本机鼠标操作，已暂停远控') : (c.displayAwake ? pdT('保持屏幕不熄灭') : '');
    b.innerHTML = icon('mouse-pointer-click', 15) +
      '<span class="pd-ctl-btext">' + esc(pdT('「ZX0XZ」正在控制电脑', [who])) + (sub ? ' · <span class="pd-ctl-bsub">' + esc(sub) + '</span>' : '') + '</span>' +
      '<button class="pd-btn pd-btn-danger pd-btn-sm" data-act="ctl-revoke">' + icon('power', 14) + esc(pdT('立即断开')) + '</button>';
  }

  function renderRail() {
    var r = route(), n = totalUnread();
    var discovery = r.transfer || ['discover', 'phone', 'tools', 'control'].indexOf(r.page) >= 0;
    var me = r.page === 'settings';
    var el = document.getElementById('rail');
    if (el) {
      var btn = function (go, ic, label, active, badge) {
        return '<button class="pd-rail-btn' + (active ? ' active' : '') + '" data-go="' + go + '" title="' + label + '" aria-label="' + label + '">' + icon(ic, 19) +
          (badge ? '<span class="pd-badge">' + (badge > 99 ? '99+' : badge) + '</span>' : '') + '</button>';
      };
      el.innerHTML = btn('chat', 'message-circle', pdT('消息'), r.page === 'chat' && !r.transfer, n) +
        btn('contacts', 'users-round', pdT('通讯录'), r.page === 'contacts', 0) +
        btn('discover', 'compass', pdT('发现'), discovery, 0) +
        btn('me', 'user', pdT('我'), me, 0);
    }
    var mb = document.getElementById('mobile-bar');
    if (mb) {
      var mbtn = function (go, ic, label, active, badge) {
        return '<button class="pd-mnav-btn' + (active ? ' active' : '') + '" data-go="' + go + '">' +
          '<span class="pd-mnav-ico">' + icon(ic, 19) + (badge ? '<span class="pd-badge">' + (badge > 99 ? '99+' : badge) + '</span>' : '') + '</span>' +
          '<span>' + esc(label) + '</span></button>';
      };
      mb.innerHTML = mbtn('chat', 'message-circle', pdT('消息'), r.page === 'chat' && !r.transfer, n) +
        mbtn('contacts', 'users-round', pdT('通讯录'), r.page === 'contacts', 0) +
        mbtn('discover', 'compass', pdT('发现'), discovery, 0) +
        mbtn('me', 'user', pdT('我'), me, 0);
    }
  }

  /** listWidthKey：左侧列表宽度的保存位置 */
  function listWidthKey() { return 'pd.listw'; }

  // 拖动中间或右侧的分隔条调整宽度，或拖动顶部栏/侧栏空白区域移动桌面窗口
  document.addEventListener('mousedown', function (e) {
    if (e.button !== 0) { return; }
    // 控制状态横幅可拖动到任意位置，避免挡住内容
    var banner = e.target.closest && e.target.closest('#ctl-banner');
    if (banner && !e.target.closest('button,[data-act]')) {
      e.preventDefault();
      var br = banner.getBoundingClientRect();
      var bStartX = e.clientX, bStartY = e.clientY;
      banner.style.transform = 'none';
      banner.style.left = br.left + 'px';
      banner.style.top = br.top + 'px';
      banner.classList.add('pd-dragging');
      function bannerMove(ev) {
        var nx = Math.max(4, Math.min(br.left + ev.clientX - bStartX, window.innerWidth - banner.offsetWidth - 4));
        var ny = Math.max(4, Math.min(br.top + ev.clientY - bStartY, window.innerHeight - banner.offsetHeight - 4));
        banner.style.left = nx + 'px';
        banner.style.top = ny + 'px';
      }
      function bannerUp() {
        document.removeEventListener('mousemove', bannerMove);
        document.removeEventListener('mouseup', bannerUp);
        banner.classList.remove('pd-dragging');
      }
      document.addEventListener('mousemove', bannerMove);
      document.addEventListener('mouseup', bannerUp);
      return;
    }
    var hitReview = e.target.closest && e.target.closest('#review-resizer');
    var hitList = !hitReview && e.target.closest && e.target.closest('#resizer');
    if (!hitReview && !hitList) {
      var dragZone = e.target.closest('.pd-windowbar,.pd-head,.pd-list-top,.pd-rail,.pd-mobile-bar,.pd-review-head');
      if (dragZone && !e.target.closest('button,a,input,select,textarea,label,[data-act],[data-go],.pd-search') && typeof window.pdWinDrag === 'function') {
        window.pdWinDrag();
      }
      return;
    }
    if (hitReview) {
      var rp = document.getElementById('review-pane');
      if (!rp) { return; }
      e.preventDefault();
      var rStartX = e.clientX, rStartW = rp.offsetWidth, rw = rStartW;
      document.body.classList.add('pd-resizing');
      function rMove(ev) {
        rw = Math.max(300, Math.min(rStartW + rStartX - ev.clientX, Math.floor(window.innerWidth * 0.72)));
        rp.style.width = rw + 'px';
      }
      function rUp() {
        document.removeEventListener('mousemove', rMove);
        document.removeEventListener('mouseup', rUp);
        document.body.classList.remove('pd-resizing');
        save('pd.reviewW', rw);
      }
      document.addEventListener('mousemove', rMove);
      document.addEventListener('mouseup', rUp);
      return;
    }
    var list = document.getElementById('list');
    if (!list) { return; }
    e.preventDefault();
    var startX = e.clientX, startW = list.offsetWidth, key = listWidthKey(), w = startW;
    document.body.classList.add('pd-resizing');
    function move(ev) {
      w = Math.max(120, Math.min(startW + ev.clientX - startX, Math.floor(window.innerWidth * 0.6)));
      list.style.width = w + 'px';
    }
    function up() {
      document.removeEventListener('mousemove', move);
      document.removeEventListener('mouseup', up);
      document.body.classList.remove('pd-resizing');
      save(key, w);
    }
    document.addEventListener('mousemove', move);
    document.addEventListener('mouseup', up);
  });
  document.addEventListener('dblclick', function (e) {
    if (e.target.closest && e.target.closest('#resizer')) {
      save(listWidthKey(), 0);
      var list = document.getElementById('list');
      if (list) { list.style.width = ''; }
    } else if (e.target.closest && e.target.closest('#review-resizer')) {
      save('pd.reviewW', 0);
      var rp = document.getElementById('review-pane');
      if (rp) { rp.style.width = ''; }
    }
  });

  function settingsBodyHtml(r) {
    var q = settingsQuery.trim().toLowerCase();
    var list = q ? SETTINGS.filter(function (s) {
      return (s[1] + ' ' + s[3] + ' ' + pdT(s[5]) + ' ' + s[5]).toLowerCase().indexOf(q) >= 0;
    }) : SETTINGS;
    if (!list.length) { return '<div class="pd-empty">' + pdT('没有找到') + '</div>'; }
    return '<div class="pd-list-sec">' + esc(pdT('设置')) + '</div>' + list.map(function (s) {
      return '<button class="pd-row' + (r.section === s[0] ? ' active' : '') + '" data-go="settings/' + s[0] + '">' +
        '<div class="pd-row-avatar"><div class="pd-avatar pd-av-tile ' + s[4] + '">' + icon(s[2], 18) + '</div></div>' +
        '<div class="pd-row-main"><div class="pd-row-line"><span class="pd-row-title">' + esc(s[1]) + '</span></div>' +
        '<div class="pd-row-sub">' + esc(s[3]) + '</div></div></button>';
    }).join('');
  }

  function renderList() {
    var el = document.getElementById('list');
    if (!el) { return; }
    var r = route();
    if (['control', 'discover', 'tools'].indexOf(r.page) >= 0) {
      el.innerHTML = '<div class="pd-list-top"><strong>' + esc(pdT('发现')) + '</strong></div>' +
        '<div class="pd-list-body">' + discoveryListRows(r) + (r.page === 'discover' ? fsRows() : '') + '</div>';
      return;
    }
    el.classList.remove('narrow');
    var lw = load(listWidthKey(), 0);
    el.style.width = lw ? lw + 'px' : '';
    if (r.page === 'chat') {
      var body = document.getElementById('rows');
      if (!body || el.dataset.sel !== (selMode ? '1' : '') || el.dataset.pm !== (isPhoneLayout() ? '1' : '')) {
        el.dataset.sel = selMode ? '1' : '';
        el.dataset.pm = isPhoneLayout() ? '1' : '';
        el.innerHTML = '<div class="pd-list-top"><label class="pd-search">' + icon('search', 14) + pdH('<input id="search" placeholder="搜索" value="') + esc(query) + '"></label>' +
          (selMode ? '' : '<div class="pd-list-acts">' +
          pdH('<button class="pd-icon-btn" data-act="history-menu" title="整理历史会话" aria-label="整理历史会话">') + icon('list-filter', 16) + '</button>' +
          pdH('<button class="pd-icon-btn" data-act="sel-start" title="批量清理" aria-label="批量清理">') + icon('list-checks', 16) + '</button>' +
          pdH('<button class="pd-icon-btn pd-btn-new" data-act="new" title="新建会话" aria-label="新建会话">') + icon('plus', 16) + '</button>' +
          '</div>') +
          '</div><div class="pd-list-body" id="rows"></div>' +
          (selMode ? '<div class="pd-selbar" id="selbar"></div>' : '');
        body = el.querySelector('.pd-list-body');
      }
      var fileRows = pinnedFileRows(r.file ? documentURL(r.ws, r.file) : '');
      body.innerHTML = fileRows + (fileRows && !visibleSessions().length ? '' : sessionRows(r.sid));
      var bar = document.getElementById('selbar');
      if (bar) {
        var n = Object.keys(selected).length;
        bar.innerHTML = '<button class="pd-btn" data-act="sel-all">' + (n && n === visibleSessions().length ? pdT('取消全选') : pdT('全选')) + '</button><span class="pd-muted pd-selcount">' + (n ? pdT('已选 ') + n + pdT(' 项') : '') + '</span>' +
          '<button class="pd-btn pd-btn-danger" data-act="sel-delete"' + (n ? '' : ' disabled') + pdH('>删除</button><button class="pd-btn" data-act="sel-cancel">完成</button>');
      }
    } else if (r.page === 'phone') {
      var wsBody = document.getElementById('ws-rows');
      var wsBack = ph.from === 'chat' ? '1' : '';
      var pm = isPhoneLayout() ? '1' : '';
      if (!wsBody || el.dataset.wsBack !== wsBack || el.dataset.pm !== pm) {
        el.dataset.wsBack = wsBack;
        el.dataset.pm = pm;
        el.innerHTML = '<div class="pd-list-top">' + (ph.from === 'chat' ? pdH('<button class="pd-icon-btn" data-act="fs-back-chat" title="返回消息" aria-label="返回消息">') + icon('chevron-left', 18) + '</button>' :
          '<button class="pd-icon-btn" data-back="discover" aria-label="' + esc(pdT('返回')) + '">' + icon('chevron-left', 18) + '</button>') +
          '<label class="pd-search">' + icon('search', 14) + pdH('<input id="ws-search" placeholder="搜索" value="') + esc(wsQuery) + '"></label>' +
          '<div class="pd-list-acts">' + (computerId ? '' : pdH('<button class="pd-icon-btn" data-act="ws-add" title="添加工作区" aria-label="添加工作区">') + icon('folder-plus', 16) + '</button>') +
          '</div></div><div class="pd-list-body" id="ws-rows"></div>';
        wsBody = el.querySelector('#ws-rows');
      }
      wsBody.innerHTML = fsRows();
    } else if (r.page === 'contacts' || r.page === 'tools') {
      var bodyId = r.page === 'contacts' ? 'contact-rows' : 'tool-rows';
      var pm2 = isPhoneLayout() ? '1' : '';
      var subBody = document.getElementById(bodyId);
      if (!subBody || el.dataset.pm !== pm2) {
        el.dataset.pm = pm2;
        el.innerHTML = PDX.listHtml(r);
      } else {
        subBody.innerHTML = PDX.listBodyHtml(r);
      }
    } else {
      var setBody = document.getElementById('settings-rows');
      var pm3 = isPhoneLayout() ? '1' : '';
      if (!setBody || el.dataset.pm !== pm3) {
        el.dataset.pm = pm3;
        el.innerHTML = '<div class="pd-list-top"><label class="pd-search">' + icon('search', 14) + pdH('<input id="settings-search" placeholder="搜索" value="') + esc(settingsQuery) + '"></label>' +
          '</div><div class="pd-list-body" id="settings-rows"></div>';
        setBody = el.querySelector('#settings-rows');
      }
      setBody.innerHTML = settingsBodyHtml(r);
    }
  }

  /** visibleSessions：列表里能看到的会话（置顶在前，按更新时间排列，按搜索词过滤） */
  function visibleSessions() {
    var q = query.trim().toLowerCase();
    return sessions.slice().sort(function (a, b) {
      if (!!b.pinned !== !!a.pinned) { return b.pinned ? 1 : -1; }
      return oldestFirst ? (a.updatedAt || 0) - (b.updatedAt || 0) : (b.updatedAt || 0) - (a.updatedAt || 0);
    }).filter(function (s) { return !hiddenSess[s.id] && (!q || (title(s) + ' ' + projectLabel(s) + ' ' + (s.cwd || '') + ' ' + (s.preview || '')).toLowerCase().indexOf(q) >= 0); });
  }

  /** sessionRows：会话列表 */
  function sessionRows(active) {
    var q = query.trim();
    var list = visibleSessions();
    if (!list.length) { return '<div class="pd-empty">' + (q ? pdT('没有找到') : pdT('还没有会话')) + '</div>'; }
    function row(s) {
      var n = unread[s.id] || 0;
      var waiting = s.state === 'awaiting';
      var sub = esc(s.preview || '');
      if (waiting) { sub = pdH('<span class="pd-red">[待审批]</span> ') + esc((s.preview || '').replace(/^待确认：/, '')); }
      else if (s.state === 'running') { sub = pdT('执行中') + (s.preview ? ' · ' + sub : '…'); }
      var mark = n ? '<span class="pd-badge">' + (n > 99 ? '99+' : n) + '</span>' : waiting ? '<span class="pd-dot"></span>' : '';
      var pick = selMode ? '<span class="pd-check' + (selected[s.id] ? ' on' : '') + '">' + (selected[s.id] ? icon('check', 12) : '') + '</span>' : '';
      return '<button class="pd-row' + (!selMode && s.id === active ? ' active' : '') + (s.pinned && s.id !== active ? ' pinned' : '') + '" ' + (selMode ? 'data-act="sel-toggle" data-id="' : 'data-go="chat/' + encodeURIComponent(s.id) + '" data-sid="') + esc(s.id) + '">' + pick +
        '<div class="pd-row-avatar">' + (PDX.sessionAvatar(s) || avatarHtml(s.kind)) + mark + '</div>' +
        '<div class="pd-row-main"><div class="pd-row-line"><span class="pd-row-title">' + esc(title(s)) + '</span>' + (s.autoApprove ? pdH('<span class="pd-tag-auto">免审批</span>') : '') +
        '<span class="pd-row-time">' + listTime(s.updatedAt) + '</span></div><div class="pd-row-sub">' +
        (s.workspaceId ? '<span class="pd-row-project">' + esc(projectLabel(s)) + '</span>' + (sub ? ' · ' : '') : '') + '<span class="pd-row-preview">' + (sub || '&nbsp;') + '</span>' + '</div></div></button>';
    }
    var assistants = list.filter(function (s) { return s.kind === 'assistant'; });
    list = list.filter(function (s) { return s.kind !== 'assistant'; });
    var assistantRows = assistants.length ? '<div class="pd-history-heading">' + esc(pdT('文件传输助手')) + '</div>' + assistants.map(row).join('') : '';
    if (historyGroup === 'recent') { return assistantRows + list.map(row).join(''); }
    var grouped = new Map(), out = assistantRows;
    list.forEach(function (s) {
      if (s.pinned) { out += row(s); return; }
      var label = historyGroup === 'project' ? projectLabel(s) : new Date(s.updatedAt || 0).toLocaleDateString(document.documentElement.lang);
      if (!grouped.has(label)) { grouped.set(label, []); }
      grouped.get(label).push(s);
    });
    grouped.forEach(function (items, label) {
      out += '<div class="pd-history-heading">' + esc(label) + '</div>' + items.map(row).join('');
    });
    return out;
  }

  function renderMain() {
    saveDocScroll(documentView);
    syncShellClass();
    var el = document.getElementById('main');
    if (!el) { return; }
    var r = route();
    el.classList.toggle('pd-doc-reading', !!(r.page === 'chat' && r.file && !r.ask));
    if (r.page !== 'settings' || (r.section !== 'documentAI' && r.section !== 'annotation')) { annoDraft = null; }
    if (window.PDDocAssist && (r.page !== 'chat' || !r.file)) { PDDocAssist.onDocumentLeave(); }
    if (r.page !== 'chat' && typeof browserState !== 'undefined' && browserState && (browserState.tabs.length > 1 || browserState.activeId !== 'tab-0')) { browserReset(); }
    if (r.page !== 'control') { PDControl.close(); }
    if (computerId && !computerConnected) {
      var reason = friendlyConnectError(computerError);
      el.innerHTML = '<div class="pd-connect-state" role="status">' +
        '<div class="pd-connect-icon">' + icon(reason ? 'wifi-off' : 'loader', 26) + '</div>' +
        '<div class="pd-connect-title">' + esc(reason ? pdT('电脑暂时连不上') : pdT('正在连接电脑…')) + '</div>' +
        '<div class="pd-connect-text">' + esc(reason || pdT('网络恢复后会自动重新连接')) + '</div>' +
        (reason ? '<div class="pd-connect-acts"><button class="pd-btn pd-btn-primary" data-act="computer-retry">' + icon('refresh-cw', 16) + esc(pdT('重新连接')) + '</button></div>' : '') +
        '</div>';
      return;
    }
    if (r.page === 'control') {
      PDX.detachTerminal();
      closeReviewPanel(true);
      PDControl.mount(el, { base: P, api: api, name: host.host.name, toast: toast, back: phoneBackHtml('discover'),
        input: function (send) {
          modal(pdT('输入文字'), '<textarea id="control-text" class="pd-input" rows="4" aria-label="' + esc(pdT('输入文字')) + '"></textarea>',
            '<button class="pd-btn pd-btn-primary" id="control-paste">' + esc(pdT('发送')) + '</button>');
          document.getElementById('control-paste').onclick = function () {
            var value = document.getElementById('control-text').value;
            closeModal();
            if (value) { send(value); }
          };
        } });
      return;
    }
    if (r.page === 'discover') {
      PDX.detachTerminal();
      closeReviewPanel(true);
      el.innerHTML = fsMain();
      return;
    }
    if (r.page !== 'chat') { PDX.detachTerminal(); }
    if (r.page === 'chat') {
      if (r.file) {
        closeReviewPanel(true);
        if ((r.ask || r.anno) && window.PDDocAssist) { PDDocAssist.onDocumentLeave(); }
        if (r.anno) { renderAnnotationPage(r); } else { renderDocument(r); }
      }
      else {
        documentView = null;
        if (window.PDDocAssist) { PDDocAssist.onDocumentLeave(); }
        if (reviewState.open && reviewState.sid && reviewState.sid !== r.sid) { closeReviewPanel(true); }
        renderChat();
        syncReviewPanelDOM();
      }
    }
    else if (r.page === 'phone') { closeReviewPanel(true); el.innerHTML = fsMain(); }
    else if (r.page === 'contacts' || r.page === 'tools') { closeReviewPanel(true); PDX.ensure(r); el.innerHTML = PDX.mainHtml(r); }
    else {
      closeReviewPanel(true);
      el.innerHTML = settingsMain(r.section);
      var settingPage = el.querySelector('[data-settings-section]');
      if (settingPage) { settingPage.addEventListener('scroll', function () { settingsScrollUntil = Date.now() + 220; }, {passive: true}); }
      if (r.section === 'security') { loadAudit(); }
    }
  }

  var pins = [], historyGroup = load('pd.historyGroup', 'recent'), oldestFirst = load('pd.oldestFirst', false);
  var documentView = null;

  function documentURL(ws, file) {
    return 'doc/' + encodeURIComponent(ws) + '/' + encodeURIComponent(file);
  }

  function isHtmlDocFile(file) { return /\.(html?|svg)$/i.test(String(file || '')); }

  /** documentPageURL：HTML/SVG 文件走页面渲染路由，其余走普通文档阅读路由 */
  function documentPageURL(ws, file) {
    return isHtmlDocFile(file) ? ('web/' + encodeURIComponent(ws) + '/' + encodeURIComponent(file)) : documentURL(ws, file);
  }

  function documentBase(ws) { return P + '/api/ws/' + encodeURIComponent(ws); }
  function documentQuery(file) { return '?path=' + encodeURIComponent(file); }
  function documentName(file) { return file.split('/').pop(); }
  function workspaceLabel(id) {
    var ws = wsById(id);
    return ws ? ws.name : id === 'computer' ? pdT('此电脑') : pdT('默认');
  }
  function projectLabel(s) {
    var ws = wsById(s.workspaceId);
    if (s.workspaceId === 'computer' && s.cwd && s.cwd !== '.') {
      return s.cwd.split('/').filter(Boolean).pop() || workspaceLabel(s.workspaceId);
    }
    if (ws && ws.name === '默认') { return ws.rootPath.split(/[/\\]/).filter(Boolean).pop() || ws.name; }
    return workspaceLabel(s.workspaceId);
  }

  function refreshPins() {
    return api('GET', P + '/api/document-pins').then(function (list) {
      pins = list || [];
      if (route().page === 'chat') { renderList(); }
      if (route().page === 'phone') { renderMain(); }
      var view = documentView;
      var button = document.getElementById('doc-pin');
      if (view && button) {
        if (button.classList.contains('pd-icon-btn')) {
          var pinned = pinnedFile(view.ws, view.file);
          var tip = pinned ? pdT('取消置顶文件') : pdT('置顶文件');
          button.innerHTML = icon(pinned ? 'pin-off' : 'pin', 18);
          button.title = tip;
          button.setAttribute('aria-label', tip);
        } else {
          button.innerHTML = pinLabel(view.ws, view.file);
        }
      }
    }).catch(function (er) { toast(er.message); });
  }

  function pinnedFile(ws, file) {
    return pins.some(function (p) { return p.workspaceId === ws && p.path === file; });
  }

  function pinLabel(ws, file) {
    var pinned = pinnedFile(ws, file);
    return icon(pinned ? 'pin-off' : 'pin', 16) + (pinned ? pdT('取消置顶') : pdT('置顶文件'));
  }

  function toggleFilePin(ws, file, pinned, isDir) {
    return api('PUT', documentBase(ws) + '/document-pin' + documentQuery(file), { pinned: pinned, isDir: !!isDir })
      .then(refreshPins).catch(function (er) { toast(er.message); });
  }

  function pinnedFileRows(active) {
    if (selMode) { return ''; }
    var q = query.trim().toLowerCase();
    var rows = pins.filter(function (p) {
      return !q || (workspaceLabel(p.workspaceId) + ' ' + p.path).toLowerCase().includes(q);
    }).map(function (p) {
      var go = p.isDir ? 'phone?ws=' + encodeURIComponent(p.workspaceId) + '&path=' + encodeURIComponent(p.path) : documentPageURL(p.workspaceId, p.path);
      return '<div class="pd-pin-row"><button class="pd-row pinned' + (active === go ? ' active' : '') +
        '" ' + (p.isDir ? 'data-act="pin-dir-open" data-ws="' + esc(p.workspaceId) + '" data-path="' + esc(p.path) + '"' : 'data-go="' + esc(go) + '"') + '><span class="pd-row-avatar">' + avatarHtml(p.isDir ? 'folder' : 'document') + '</span><span class="pd-row-main">' +
        '<span class="pd-row-line"><span class="pd-row-title">' + esc(documentName(p.path)) + '</span>' +
        '<span class="pd-row-time">' + listTime(p.updatedAt) + '</span></span><span class="pd-row-sub">' +
        esc(projectLabel(p)) + '</span></span></button>' +
        pdH('<button class="pd-icon-btn pd-unpin" title="取消置顶" aria-label="取消置顶" data-act="doc-unpin" data-ws="') + esc(p.workspaceId) +
        '" data-path="' + esc(p.path) + '">' + icon('pin-off', 16) + '</button></div>';
    }).join('');
    return rows ? '<div class="pd-history-heading">' + esc(pdT('文件管理')) + '</div>' + rows : '';
  }

  var annoPage = null;

  /** renderAnnotationPage：独立的 AI 增强阅读完整列表页（不再把所有批注塞进悬浮小窗） */
  function renderAnnotationPage(r) {
    var main = document.getElementById('main');
    if (!main) { return; }
    var file = r.file, ws = r.ws;
    main.innerHTML = '<header class="pd-head">' +
      '<button class="pd-icon-btn" data-go="' + esc(documentPageURL(ws, file)) + '" title="' + esc(pdT('返回文档阅读')) + '" aria-label="' + esc(pdT('返回文档阅读')) + '">' + icon('chevron-left', 18) + '</button>' +
      '<div class="pd-head-main"><div class="pd-head-title">' + esc(pdT('AI 增强阅读')) + '</div><div class="pd-head-sub">' + esc(documentName(file)) + '</div></div>' +
      '<div class="pd-head-acts">' +
      '<button class="pd-btn" data-go="settings/annotation">' + icon('settings', 15) + esc(pdT('AI 增强阅读设置')) + '</button>' +
      '<button class="pd-icon-btn" data-act="annopage-reload" title="' + esc(pdT('刷新')) + '" aria-label="' + esc(pdT('刷新')) + '">' + icon('refresh-cw', 16) + '</button>' +
      '</div></header>' +
      '<div class="pd-doc-anno-page" id="anno-page"><div class="pd-empty">' + esc(pdT('正在读取…')) + '</div></div>';
    loadAnnotationPage(false);
  }

  function annotationPageHtml() {
    var st = annoPage;
    if (!st) { return '<div class="pd-empty">' + esc(pdT('正在读取…')) + '</div>'; }
    var items = st.items || [];
    var busy = !!st.busy;
    var head = '<div class="pd-anno-page-head"><div><div class="pd-anno-page-title">' + esc(pdT('全部批注')) + ' · ' + items.length + esc(pdT(' 条')) + '</div>' +
      '<div class="pd-muted" style="font-size:0.75rem;margin-top:2px">' + esc(st.scanned ? pdT('以下为该文档已生成的 AI 增强阅读词条，点击「生成解答」可按需生成简短解读。') : pdT('这篇文档还没有生成 AI 增强阅读词条。')) + '</div></div>' +
      '<div class="pd-actions"><button class="pd-btn" data-act="annopage-generate"' + (busy ? ' disabled' : '') + '>' + icon('sparkles', 15) + esc(pdT(items.length ? '重新生成全部批注' : '生成 AI 增强阅读')) + '</button></div></div>';
    if (!items.length) {
      return head + '<div class="pd-empty">' + esc(pdT('还没有批注词条，点击上方按钮生成')) + '</div>';
    }
    var cards = items.map(function (item, i) {
      var ans = String(item.answer || '').trim();
      var loadingAns = busy && st.answeringId === item.id;
      var fus = Array.isArray(item.followUps) ? item.followUps : [];
      var fuHtml = fus.length ? '<div class="pd-anno-fu-chips" style="margin-top:8px">' + fus.map(function (fu) {
        return '<span class="pd-anno-fu-chip' + (fu && fu.answer ? ' done' : '') + '">' + esc((fu && fu.question) || '') + '</span>';
      }).join('') + '</div>' : '';
      return '<article class="pd-anno-page-item" data-anno-item="' + esc(item.id) + '">' +
        '<div class="pd-anno-page-item-head"><span class="pd-anno-page-idx">' + (i + 1) + '</span>' +
        '<button type="button" class="pd-read-anchor-v" data-go="' + esc(documentPageURL(st.ws, st.file)) + '" title="' + esc(pdT('返回文档阅读')) + '">' + esc(item.anchorText || '') + '</button>' +
        (ans ? '<span class="pd-tag pd-tag-ok">' + esc(pdT('已解答')) + '</span>' : '<span class="pd-tag">' + esc(pdT('待解答')) + '</span>') +
        '<span style="flex:1"></span>' +
        (!ans ? '<button class="pd-btn pd-btn-sm" data-act="annopage-answer" data-id="' + esc(item.id) + '"' + (busy ? ' disabled' : '') + '>' + icon('sparkles', 13) + esc(loadingAns ? pdT('生成中…') : pdT('生成解答')) + '</button>' : '') +
        '</div>' +
        '<div class="pd-anno-page-q">' + esc(item.question || '') + '</div>' +
        (ans ? '<div class="pd-anno-page-ans pd-md">' + md(ans, { ws: st.ws, file: st.file }) + '</div>' : '') +
        (fuHtml ? '<div class="pd-anno-page-fu">' + fuHtml + '</div>' : '') +
        '</article>';
    }).join('');
    return head + '<div class="pd-anno-page-list">' + cards + '</div>';
  }

  function paintAnnotationPage() {
    var page = document.getElementById('anno-page');
    if (page) { page.innerHTML = annotationPageHtml(); }
  }

  function loadAnnotationPage(showToast) {
    var r = route();
    if (!r.anno || !r.file) { return; }
    var ws = r.ws, file = r.file;
    api('GET', documentBase(ws) + '/document-annotations' + documentQuery(file)).then(function (res) {
      if (route().anno !== true || route().file !== file || route().ws !== ws) { return; }
      annoPage = {
        ws: ws, file: file,
        contentHash: (res && res.contentHash) || '',
        scanned: !!(res && res.scanned),
        chatId: (res && res.chatId) || '',
        items: (res && Array.isArray(res.items)) ? res.items.slice() : [],
        busy: false, answeringId: ''
      };
      paintAnnotationPage();
      if (showToast) { toast(pdT('已刷新')); }
    }).catch(function (er) { toast((er && er.message) || pdT('读取失败')); });
  }

  function generateAnnotationPage(force) {
    var r = route();
    if (!r.anno || !r.file || !annoPage) { return; }
    if (annoPage.busy) { return; }
    annoPage.busy = true;
    paintAnnotationPage();
    api('POST', documentBase(r.ws) + '/document-annotations/extract' + documentQuery(r.file), force ? { force: true } : {}).then(function (res) {
      if (!annoPage) { return; }
      annoPage.busy = false;
      annoPage.scanned = true;
      annoPage.contentHash = (res && res.contentHash) || annoPage.contentHash;
      annoPage.chatId = (res && res.chatId) || annoPage.chatId;
      annoPage.items = (res && Array.isArray(res.items)) ? res.items.slice() : [];
      if (window.PDDocAssist && PDDocAssist.markConfigChanged) { PDDocAssist.markDocSig && PDDocAssist.markDocSig({ ws: annoPage.ws, file: annoPage.file }); }
      paintAnnotationPage();
      toast(pdT('已生成 AI 增强阅读'));
    }).catch(function (er) {
      if (annoPage) { annoPage.busy = false; paintAnnotationPage(); }
      toast((er && er.message) || pdT('生成失败'));
    });
  }

  function answerAnnotationPageItem(id) {
    var r = route();
    if (!r.anno || !r.file || !annoPage || annoPage.busy) { return; }
    annoPage.busy = true;
    annoPage.answeringId = id;
    paintAnnotationPage();
    api('POST', documentBase(r.ws) + '/document-annotations/answer' + documentQuery(r.file), { id: id }).then(function (updated) {
      if (!annoPage) { return; }
      annoPage.busy = false;
      annoPage.answeringId = '';
      annoPage.items = annoPage.items.map(function (it) { return it.id === updated.id ? updated : it; });
      paintAnnotationPage();
    }).catch(function (er) {
      if (annoPage) { annoPage.busy = false; annoPage.answeringId = ''; paintAnnotationPage(); }
      toast((er && er.message) || pdT('生成解读失败'));
    });
  }

  function documentRequest(view, method, id, suffix, body) {
    var path = documentBase(view.ws) + '/document-chats' + (id ? '/' + encodeURIComponent(id) : '') + (suffix || '');
    return api(method, path + documentQuery(view.file), body);
  }

  function documentActive(view) {
    var r = route();
    return documentView === view && r.ws === view.ws && r.file === view.file;
  }

  function loadDocumentHistory(view, restore) {
    return documentRequest(view, 'GET').then(function (list) {
      view.history = list || [];
      if (restore && view.history.length) {
        return documentRequest(view, 'GET', view.history[0].id).then(function (chat) {
          view.chat = chat;
          attachActiveDocumentTurn(view, chat);
        });
      }
    });
  }

  function attachActiveDocumentTurn(view, chat) {
    if (!view || !chat || !chat.activeTurn) { return; }
    var at = chat.activeTurn;
    if (at.running) {
      view.pending = { question: at.question || '', reasoning: at.reasoning || '', answer: at.answer || '' };
      view.busy = true;
      view.streamStarted = true;
      renderDocumentChat(view);
      resumeDocumentQuestion(view);
    } else if (at.error && at.code !== 'document_chat_interrupted') {
      view.error = PdI18n.error(at.error);
    }
  }

  function documentLabel(c) { return c.title || pdT('新建对话'); }

  /** finishDocBusy：结束本轮文档操作并续发队列里的下一条问题 */
  function finishDocBusy(view) {
    if (!view) { return; }
    view.busy = false;
    view.pending = null;
    view.abortController = null;
    if (documentActive(view)) {
      if (route().ask) { renderDocumentChat(view); }
      if (window.PDDocAssist) { PDDocAssist.onDocumentRender(view); }
      if (route().ask) { Promise.resolve().then(function () { drainDocumentQueue(view); }); }
    }
  }

  function runDocument(view, job) {
    if (!view || view.busy) { return; }
    view.busy = true;
    view.error = '';
    view.needsModel = false;
    renderDocumentChat(view);
    Promise.resolve().then(job).catch(function (er) {
      if (er && er.code === 'document_chat_interrupted') { return; }
      view.error = errText(er, pdT('无法打开文档对话'));
      view.needsModel = er && er.code === 'document_ai_not_configured';
    }).finally(function () {
      finishDocBusy(view);
    });
  }

  var docOutlineOpen = load('pd.docOutlineOpen', false);

  function docStateKey(prefix, ws, file) { return prefix + ws + '::' + file; }
  function docNotesLoad(ws, file) { return load(docStateKey('pd.docNotes.', ws, file), []); }
  function docNotesSave(ws, file, list) { save(docStateKey('pd.docNotes.', ws, file), list); }

  function autoGrow(el) {
    if (!el) { return; }
    var cs = getComputedStyle(el);
    var minH = parseFloat(cs.minHeight) || 76;
    var maxH = parseFloat(cs.maxHeight) || 220;
    el.style.height = 'auto';
    var next = Math.max(minH, Math.min(maxH, el.scrollHeight));
    el.style.height = next + 'px';
    el.style.overflowY = el.scrollHeight > maxH ? 'auto' : 'hidden';
  }

  function saveDocScroll(view) {
    if (!view) { return; }
    var body = document.getElementById('doc-preview-body');
    if (!body || (view.source && !view.source.contains(body))) { return; }
    var top = body.scrollTop || 0;
    view.scrollTop = top;
    save(docStateKey('pd.docOffset.', view.ws, view.file), top);
  }

  function restoreDocScroll(view) {
    var body = document.getElementById('doc-preview-body');
    if (!view || !body) { return; }
    var saved = typeof view.scrollTop === 'number' ? view.scrollTop : load(docStateKey('pd.docOffset.', view.ws, view.file), 0);
    if (saved > 0) {
      view.restoringScroll = true;
      body.scrollTop = saved;
      requestAnimationFrame(function () {
        var b = document.getElementById('doc-preview-body');
        if (b && documentActive(view) && !route().ask) {
          b.scrollTop = saved;
          updateDocReadingUI(view, true);
        }
        view.restoringScroll = false;
      });
    } else {
      updateDocReadingUI(view, true);
    }
  }

  function stripDocLineMarks(s) {
    return String(s || '')
      .replace(/!\[([^\]]*)\]\([^)]+\)/g, '$1')
      .replace(/\[([^\]]+)\]\([^)]+\)/g, '$1')
      .replace(/^\s{0,3}(#{1,6}\s+|>\s*|[-*+]\s+|\d+\.\s+)/, '')
      .replace(/[`*_~]/g, '')
      .replace(/\s+/g, ' ')
      .trim();
  }

  function trimBlankEdges(lines) {
    var a = 0, b = lines.length;
    while (a < b && !lines[a].trim()) { a++; }
    while (b > a && !lines[b - 1].trim()) { b--; }
    return lines.slice(a, b);
  }

  function pickContextLines(lines, idx, dir, count) {
    var out = [];
    for (var i = idx + dir; i >= 0 && i < lines.length && out.length < count; i += dir) {
      if (!lines[i].trim()) { continue; }
      if (dir < 0) { out.unshift(lines[i]); } else { out.push(lines[i]); }
    }
    return out;
  }

  function extractDocContext(view, rawSelected) {
    var sel = String(rawSelected || '').replace(/\r\n?/g, '\n').trim();
    if (!sel) { return null; }
    var body = document.getElementById('doc-preview-body');
    var ratio = docScrollRatio(body);
    var srcText = (view && typeof view.sourceText === 'string' && view.sourceText) ? view.sourceText : (body ? body.innerText || '' : '');
    var candidates = [];
    if (srcText) { candidates.push({ lines: srcText.replace(/\r\n?/g, '\n').split('\n'), strip: true }); }
    if (body && body.innerText && srcText !== body.innerText) {
      candidates.push({ lines: body.innerText.replace(/\r\n?/g, '\n').split('\n'), strip: false });
    }
    var selLines = sel.split('\n').map(function (l) { return l.replace(/\s+/g, ' ').trim(); }).filter(Boolean);
    for (var c = 0; c < candidates.length; c++) {
      var lines = candidates[c].lines;
      var norm = lines.map(function (l) {
        return candidates[c].strip ? stripDocLineMarks(l) : l.replace(/\s+/g, ' ').trim();
      });
      var approx = Math.round(ratio * Math.max(0, lines.length - 1));
      var matches = [];
      if (selLines.length <= 1) {
        var needle = selLines[0] || sel;
        for (var i = 0; i < lines.length; i++) {
          if ((norm[i] && norm[i].indexOf(needle) !== -1) || lines[i].indexOf(needle) !== -1) {
            matches.push({ start: i, end: i });
          }
        }
      } else {
        for (var i2 = 0; i2 < lines.length; i2++) {
          if (!norm[i2] || (norm[i2].indexOf(selLines[0]) === -1 && selLines[0].indexOf(norm[i2]) === -1)) { continue; }
          var j = i2, k = 1, gaps = 0;
          while (k < selLines.length && j + 1 < lines.length && gaps <= 4) {
            j++;
            if (!norm[j]) { gaps++; continue; }
            if (norm[j].indexOf(selLines[k]) !== -1 || selLines[k].indexOf(norm[j]) !== -1) { k++; gaps = 0; }
            else { gaps++; }
          }
          if (k === selLines.length) { matches.push({ start: i2, end: j }); }
        }
      }
      if (matches.length) {
        matches.sort(function (a, b) { return Math.abs(a.start - approx) - Math.abs(b.start - approx); });
        var hit = matches[0];
        var block = trimBlankEdges(lines.slice(hit.start, hit.end + 1));
        return {
          selected: block.length ? block.join('\n') : sel,
          displaySelected: sel,
          before: pickContextLines(lines, hit.start, -1, 3),
          after: pickContextLines(lines, hit.end, 1, 3)
        };
      }
    }
    return { selected: sel, displaySelected: sel, before: [], after: [] };
  }

  function composeDocQuestion(quote, rawQuestion) {
    var q = rawQuestion.trim() || (quote ? pdT('请结合上下文解释或分析选中的这部分内容') : '');
    if (!quote) { return q; }
    var parts = [pdT('【选中内容】') + '\n' + quote.selected];
    if (quote.before && quote.before.length) {
      parts.push(pdT('【前文参考（前 ') + quote.before.length + pdT(' 行）】') + '\n' + quote.before.join('\n'));
    }
    if (quote.after && quote.after.length) {
      parts.push(pdT('【后文参考（后 ') + quote.after.length + pdT(' 行）】') + '\n' + quote.after.join('\n'));
    }
    var prefix = parts.join('\n\n') + '\n\n' + pdT('问题：');
    var maxPrefix = Math.max(0, 4000 - q.length);
    if (prefix.length > maxPrefix) {
      var trimmed = quote.selected.slice(0, Math.max(80, maxPrefix - 40));
      prefix = pdT('【选中内容】') + '\n' + trimmed + (trimmed.length < quote.selected.length ? '…' : '') + '\n\n' + pdT('问题：');
      if (prefix.length > maxPrefix) { prefix = prefix.slice(0, maxPrefix); }
    }
    return (prefix + q).slice(0, 4000);
  }

  function renderDocument(r) {
    var main = document.getElementById('main');
    if (documentView && documentView.ws === r.ws && documentView.file === r.file && r.ask) {
      saveDocScroll(documentView);
    }
    var view = documentView;
    if (!view || view.ws !== r.ws || view.file !== r.file) {
      saveDocScroll(documentView);
      if (window.PDDocAssist && PDDocAssist.onDocumentLeave) { PDDocAssist.onDocumentLeave(); }
      view = documentView = { ws: r.ws, file: r.file, history: [], chat: null, busy: false, draft: '', quote: null, toc: [], draftSystemPrompt: '', docAttachments: [], queued: [], autoFollow: true };
    }
    if (!view.queued) { view.queued = []; }
    if (typeof view.autoFollow !== 'boolean') { view.autoFollow = true; }
    var previousSource = r.web ? null : view.source;
    if (r.web) { view.source = null; }
    var phone = isPhoneLayout();
    var pinned = pinnedFile(view.ws, view.file);
    var pinTip = pinned ? pdT('取消置顶文件') : pdT('置顶文件');
    var navBtn = phone
      ? '<button class="pd-icon-btn" data-go="' + esc(r.ask ? documentPageURL(view.ws, view.file) : 'chat') + '" title="' + esc(pdT('返回')) + '" aria-label="' + esc(pdT('返回')) + '">' + icon('chevron-left', 16) + '</button>'
      : '<button class="pd-icon-btn" data-act="doc-toggle-nav" title="' + esc(docCollapsed ? pdT('展开左侧栏') : pdT('收起左侧栏')) + '" aria-label="' + esc(docCollapsed ? pdT('展开左侧栏') : pdT('收起左侧栏')) + '">' + icon(docCollapsed ? 'panel-left-open' : 'panel-left-close', 16) + '</button>';
    var isPhoneFile = view.ws === 'phone' || view.ws.indexOf('@phone:') === 0;
    var hasOutlineBtn = !isImage(view.file);
    var readActs = '<button class="pd-icon-btn" data-act="doc-open-folder" title="' + esc(pdT('返回上一级')) + '" aria-label="' + esc(pdT('返回上一级')) + '">' + icon('arrow-left', 16) + '</button>' +
      (!isPhoneFile ? '<button class="pd-icon-btn" id="doc-pin" data-act="doc-pin" title="' + esc(pinTip) + '" aria-label="' + esc(pinTip) + '">' + icon(pinned ? 'pin-off' : 'pin', 16) + '</button>' : '') +
      (!isImage(view.file) && !isPhoneFile ? '<button class="pd-icon-btn" data-go="' + esc(documentURL(view.ws, view.file) + '?anno') + '" title="' + esc(pdT('AI 增强阅读')) + '" aria-label="' + esc(pdT('AI 增强阅读')) + '">' + icon('book-marked', 16) + '</button>' : '') +
      (!isPhoneFile ? '<button class="pd-icon-btn" data-go="' + esc(documentURL(view.ws, view.file) + '?ask') + '" title="' + esc(pdT('问文档')) + '" aria-label="' + esc(pdT('问文档')) + '">' + icon('messages-square', 16) + '</button>' : '') +
      (!isImage(view.file) && !isPhoneFile ? '<button class="pd-icon-btn" data-act="doc-notes" title="' + esc(pdT('书签与评论')) + '" aria-label="' + esc(pdT('书签与评论')) + '">' + icon('bookmark', 16) + '</button>' : '') +
      (hasOutlineBtn ? '<button class="pd-icon-btn' + (!phone && docOutlineOpen ? ' active' : '') + '" id="doc-outline-btn" data-act="doc-outline" title="' + esc(pdT('目录')) + '" aria-label="' + esc(pdT('目录')) + '">' + icon('list-tree', 16) + '</button>' : '') +
      (!phone ? '<button class="pd-icon-btn' + (docFullscreen ? ' active' : '') + '" id="doc-fullscreen-btn" data-act="doc-fullscreen" aria-pressed="' + (docFullscreen ? 'true' : 'false') + '" title="' + esc(docFullscreen ? pdT('退出全屏') : pdT('全屏')) + '" aria-label="' + esc(docFullscreen ? pdT('退出全屏') : pdT('全屏')) + '">' + icon(docFullscreen ? 'minimize' : 'maximize', 16) + '</button>' : '') +
      '<button class="pd-icon-btn" data-act="doc-more" title="' + esc(pdT('更多')) + '" aria-label="' + esc(pdT('更多')) + '">' + icon('ellipsis', 16) + '</button>';
    main.innerHTML = '<header class="pd-head">' + navBtn + '<div class="pd-head-main"><div class="pd-head-title">' + esc(documentName(view.file)) +
      '</div><div class="pd-head-sub">' + esc(workspaceLabel(view.ws)) + '</div></div><div class="pd-head-acts">' +
      (r.ask ? '<button class="pd-btn" data-go="' + esc(documentPageURL(view.ws, view.file)) + '">' + icon('arrow-left', 16) + esc(pdT('返回')) + '</button>' : readActs) +
      '</div></header>' + (r.ask ? '<section id="doc-chat" class="pd-doc-chat pd-doc-chat-full"></section>' : '<section id="doc-source" class="pd-doc-source"></section>');
    if (!r.ask) {
      if (previousSource) {
        view.restoringScroll = true;
        main.querySelector('#doc-source').replaceWith(previousSource);
        syncDocOutlinePanel(view);
        restoreDocScroll(view);
        if (window.PDDocAssist) { PDDocAssist.onPreviewReady(view, document.getElementById('doc-preview-body')); }
      } else {
        view.source = main.querySelector('#doc-source');
        renderDocumentPreview(view);
      }
      return;
    }
    renderDocumentChat(view);
    if (view.quote) {
      requestAnimationFrame(function () {
        var inp = document.getElementById('doc-input');
        if (inp) { inp.focus(); autoGrow(inp); }
      });
    }
    if (!view.loaded) {
      view.loaded = true;
      runDocument(view, function () { return loadDocumentHistory(view, true); });
    } else if (view.chat && !view.busy) {
      documentRequest(view, 'GET', view.chat.id).then(function (chat) {
        if (!documentActive(view)) { return; }
        view.chat = chat;
        attachActiveDocumentTurn(view, chat);
        renderDocumentChat(view);
      }).catch(function () {});
    }
  }


  var docMsgsScrollUntil = 0;

  /** captureDocScrollAnchor：记录当前文档对话区顶部可见问答的位置，避免重绘跳回底部 */
  function captureDocScrollAnchor(el) {
    if (!el || !el.firstElementChild) { return null; }
    var er = el.getBoundingClientRect();
    for (var ch = el.firstElementChild; ch; ch = ch.nextElementSibling) {
      var key = ch.getAttribute('data-doc-turn') || '';
      var cr = ch.getBoundingClientRect();
      if (key && cr.bottom > er.top + 1) {
        return { key: key, topDelta: cr.top - er.top, scrollTop: el.scrollTop };
      }
    }
    return { key: '', topDelta: 0, scrollTop: el.scrollTop };
  }

  /** restoreDocScrollAnchor：重绘后把视口恢复到用户正在查看的历史消息位置 */
  function restoreDocScrollAnchor(el, anchor) {
    if (!el || !anchor) { return; }
    if (anchor.key) {
      var target = el.querySelector('[data-doc-turn="' + CSS.escape(anchor.key) + '"]');
      if (target) {
        var er = el.getBoundingClientRect(), nr = target.getBoundingClientRect();
        el.scrollTop += (nr.top - er.top) - anchor.topDelta;
        return;
      }
    }
    el.scrollTop = anchor.scrollTop;
  }

  /** bindDocMsgsScroll：监听文档对话区滚轮、触控与滚动条操作，向上查看历史时立即暂停自动追底 */
  function bindDocMsgsScroll(view, msgs) {
    if (!view || !msgs || msgs.dataset.docScrollBound) { return; }
    msgs.dataset.docScrollBound = '1';
    if (typeof view.autoFollow !== 'boolean') { view.autoFollow = true; }
    var distFromBottom = function () { return msgs.scrollHeight - msgs.scrollTop - msgs.clientHeight; };
    var markScrollInteract = function () { docMsgsScrollUntil = Date.now() + 260; };
    msgs.addEventListener('wheel', function (e) {
      markScrollInteract();
      if (e.deltaY < 0) { view.autoFollow = false; }
    }, { passive: true });
    msgs.addEventListener('touchstart', markScrollInteract, { passive: true });
    msgs.addEventListener('touchmove', function () {
      markScrollInteract();
      if (distFromBottom() > 24) { view.autoFollow = false; }
    }, { passive: true });
    msgs.addEventListener('scroll', function () {
      var dist = distFromBottom();
      view.chatScrollTop = msgs.scrollTop;
      var byProgram = view.lastProgramScrollAt && (Date.now() - view.lastProgramScrollAt <= 80);
      if (dist > 24) {
        if (!byProgram) {
          view.autoFollow = false;
          markScrollInteract();
        }
      } else if (dist <= 12 && Date.now() >= docMsgsScrollUntil) {
        view.autoFollow = true;
      }
    }, { passive: true });
  }

  function docToolbarHtml(view) {
    var c = view.chat;
    var disabled = view.busy ? ' disabled' : '';
    var activePrompt = c ? (c.systemPrompt || '') : (view.draftSystemPrompt || '');
    var presetBadge = docPromptLabel(activePrompt);
    return pdH('<label for="doc-history">文档对话</label><select class="pd-input" id="doc-history"') + disabled + '>' +
      (c ? '' : pdH('<option value="">尚无对话</option>')) + view.history.map(function (chat) {
        return '<option value="' + esc(chat.id) + '"' + (c && c.id === chat.id ? ' selected' : '') + '>' + esc(documentLabel(chat)) + '</option>';
      }).join('') + '</select>' +
      '<button class="pd-doc-prompt-pill' + (activePrompt ? ' active' : '') + '" data-act="doc-prompt" title="' + esc(pdT('系统提示词预设')) + '"' + disabled + '>' + icon('sliders-horizontal', 14) + '<span>' + esc(presetBadge) + '</span></button>' +
      pdH('<button class="pd-icon-btn" data-act="doc-new" title="新建对话" aria-label="新建对话"') + disabled + '>' + icon('plus', 18) + '</button>' +
      pdH('<button class="pd-icon-btn" data-act="doc-knowledge" title="关联知识库" aria-label="关联知识库"') + (view.busy ? ' disabled' : '') + '>' + icon('book-open', 17) + '</button>' +
      (c ? pdH('<button class="pd-icon-btn" data-act="doc-settings" title="对话设置" aria-label="对话设置"') + disabled + '>' + icon('settings', 17) + '</button>' +
        pdH('<button class="pd-icon-btn" data-act="doc-delete" title="删除对话" aria-label="删除对话"') + disabled + '>' + icon('trash', 16) + '</button>' : '');
  }

  function docComposeMetaHtml(view) {
    var quoteHtml = '';
    if (view.quote) {
      var q = view.quote;
      var ctxParts = [];
      if (q.before && q.before.length) { ctxParts.push(pdT('前 ') + q.before.length + pdT(' 行')); }
      if (q.after && q.after.length) { ctxParts.push(pdT('后 ') + q.after.length + pdT(' 行')); }
      var ctxBadge = ctxParts.length ? pdT('（附') + ctxParts.join(' · ') + pdT('上下文）') : '';
      quoteHtml = '<div class="pd-doc-quote"><div class="pd-doc-quote-head">' + icon('messages-square', 14) +
        '<span>' + esc(pdT('已引用选中内容') + ctxBadge) + '</span>' +
        '<button class="pd-icon-btn" data-act="doc-quote-clear" title="' + esc(pdT('移除引用')) + '" aria-label="' + esc(pdT('移除引用')) + '">' + icon('x', 14) + '</button></div>' +
        '<div class="pd-doc-quote-body">' +
        (q.before && q.before.length ? '<div class="pd-doc-quote-ctx">' + esc(q.before.join('\n')) + '</div>' : '') +
        '<div class="pd-doc-quote-sel">' + esc(q.selected) + '</div>' +
        (q.after && q.after.length ? '<div class="pd-doc-quote-ctx">' + esc(q.after.join('\n')) + '</div>' : '') +
        '</div></div>';
    }
    var attachmentHtml = (view.docAttachments || []).length ? '<div class="pd-pending" id="doc-attachments">' + view.docAttachments.map(function (a, i) {
      return '<span>' + esc(a.name) + '<button class="pd-icon-btn" style="width:18px;height:18px" data-act="doc-attach-remove" data-i="' + i + pdH('" aria-label="移除">') + icon('x', 12) + '</button></span>';
    }).join('') + '</div>' : '';
    var errHtml = view.error ? '<div class="pd-warn" role="alert">' + esc(view.error) + (view.needsModel ?
      '<button class="pd-btn" data-go="settings/documentAI">' + esc(pdT('前往 AI 配置')) + '</button>' : '') +
      (view.lastQuestion && !view.needsModel ? '<button class="pd-btn" data-act="doc-retry">' + esc(pdT('重试')) + '</button>' : '') + '</div>' : '';
    return errHtml + quoteHtml + attachmentHtml;
  }

  function docMessagesHtml(view, open) {
    var c = view.chat;
    var turns = (c ? c.turns : []).concat(view.pending ? [view.pending] : []);
    var queued = view.queued || [];
    if (!turns.length && !queued.length) {
      return '<div class="pd-empty">' + (view.busy ? pdT('正在处理…') : pdT('输入关于这份文档的问题')) + '</div>';
    }
    var out = turns.map(function (turn, i) {
      var turnKey = turn === view.pending ? 'pending' : ('t-' + i);
      return '<div class="pd-doc-turn" data-doc-turn="' + turnKey + '">' +
        '<div class="pd-doc-question">' + esc(turn.question) + '</div>' +
        (turn !== view.pending ? '<div class="pd-doc-turn-acts pd-doc-turn-acts-q">' +
          '<button type="button" class="pd-link" data-act="doc-copy-question" data-turn="' + i + '">' + icon('copy', 12) + esc(pdT('复制')) + '</button>' +
          '<button type="button" class="pd-link pd-link-danger" data-act="doc-delete-turn" data-turn="' + i + '">' + icon('trash', 12) + esc(pdT('删除')) + '</button></div>' : '') +
        (turn.reasoning || turn === view.pending ? '<details class="pd-doc-reasoning" data-turn="' + i + '"' +
          (open.includes(String(i)) ? ' open' : '') + (turn.reasoning ? '' : ' hidden') + (turn === view.pending ? ' data-pending' : '') +
          '><summary>' + esc(pdT('模型思考')) + '</summary><div>' + esc(turn.reasoning || '') + '</div></details>' : '') +
        '<div class="pd-md pd-doc-answer' + (turn === view.pending ? ' pd-doc-pending' : '') + '">' +
        (turn === view.pending
          ? (turn.answer ? esc(turn.answer) : '<span class="pd-waiting-inline"><span class="pd-typing" aria-hidden="true"><i></i><i></i><i></i></span><span class="pd-waiting-text">' + esc(turn.reasoning ? pdT('正在整理回答…') : pdT('正在思考并生成回答…')) + '</span></span>')
          : md(turn.answer, { ws: view.ws, file: view.file })) + '</div>' +
        (turn !== view.pending && turn.answer ? '<div class="pd-doc-turn-acts">' +
          '<button type="button" class="pd-link" data-act="doc-copy-turn" data-turn="' + i + '">' + icon('copy', 13) + esc(pdT('复制')) + '</button>' +
          '<button type="button" class="pd-link" data-act="doc-follow-turn" data-turn="' + i + '">' + icon('message-circle-plus', 13) + esc(pdT('追问')) + '</button>' +
          '<button type="button" class="pd-link pd-link-danger" data-act="doc-delete-turn" data-turn="' + i + '">' + icon('trash', 13) + esc(pdT('删除')) + '</button></div>' : '') +
        '</div>';
    }).join('');
    out += queued.map(function (q) {
      return '<div class="pd-doc-turn" data-doc-turn="q-' + esc(q.id) + '">' +
        '<div class="pd-doc-question pd-doc-queued">' + esc(q.question) + '</div>' +
        '<div class="pd-queued-row"><span class="pd-queued">' + esc(pdT('排队中，当前回答完成后发送')) + '</span>' +
        '<button class="pd-queued-btn pd-queued-force" data-act="doc-q-force" data-qid="' + esc(q.id) + '">' + esc(pdT('打断并发送')) + '</button>' +
        '<button class="pd-queued-btn" data-act="doc-q-edit" data-qid="' + esc(q.id) + '">' + esc(pdT('编辑')) + '</button>' +
        '<button class="pd-queued-btn danger" data-act="doc-q-cancel" data-qid="' + esc(q.id) + '">' + esc(pdT('撤销')) + '</button></div></div>';
    }).join('');
    return out;
  }

  function docSendBarHtml(view) {
    var c = view.chat, limit = c ? c.maxTurns : 50, count = c ? c.turns.length : 0;
    var queued = view.queued || [];
    var canInterrupt = !!(view.busy && view.pending);
    return '<span class="pd-muted">' + count + ' / ' + limit + (queued.length ? esc(pdT(' · 排队 ') + queued.length) : '') + '</span>' +
      '<div class="pd-composer-actions">' +
      '<button class="pd-btn pd-interrupt-btn" id="doc-interrupt-btn" data-act="doc-interrupt" title="' + esc(pdT('打断当前生成')) + '"' + (canInterrupt ? '' : ' hidden') + '>' + icon('square', 14) + esc(pdT('打断执行')) + '</button>' +
      '<button class="pd-btn pd-btn-primary" id="doc-send-btn" data-act="doc-send"' + (count >= limit ? ' disabled' : '') + '>' +
      icon('send', 16) + esc(view.busy ? pdT('加入排队') : pdT('发送')) + '</button></div>';
  }

  function docInputPlaceholder(view, count, limit) {
    if (count >= limit) { return pdT('已达到上限，请新建对话'); }
    if (view.busy) { return pdT('回答生成中，Enter 加入排队，Ctrl/⌘ + Enter 或 Shift + Enter 换行…'); }
    return pdT('问这份文档（Enter 发送，Ctrl/⌘ + Enter 或 Shift + Enter 换行）…');
  }

  function renderDocumentChat(view, forceBottom) {
    var el = document.getElementById('doc-chat');
    if (!el || !documentActive(view)) { return; }
    var c = view.chat, limit = c ? c.maxTurns : 50, count = c ? c.turns.length : 0;
    var existingMsgs = document.getElementById('doc-msgs');
    var existingInput = document.getElementById('doc-input');
    var open = Array.from(el.querySelectorAll('.pd-doc-reasoning[open]'), function (detail) { return detail.dataset.turn; });

    // 1、已挂载时只局部刷新工具栏、消息区、附件提示与底部按钮，保留输入框焦点、中文输入法选词与消息滚动位置
    if (existingMsgs && existingInput && el.contains(existingInput)) {
      var anchor = (!forceBottom && !view.autoFollow) ? captureDocScrollAnchor(existingMsgs) : null;
      var toolbar = document.getElementById('doc-toolbar');
      if (toolbar) { toolbar.innerHTML = docToolbarHtml(view); }
      existingMsgs.innerHTML = docMessagesHtml(view, open);
      var meta = document.getElementById('doc-compose-meta');
      if (meta) { meta.innerHTML = docComposeMetaHtml(view); }
      var attachImg = el.querySelector('[data-act="doc-attach-image"]');
      var attachFile = el.querySelector('[data-act="doc-attach-file"]');
      if (attachImg) { attachImg.disabled = count >= limit; }
      if (attachFile) { attachFile.disabled = count >= limit; }
      existingInput.disabled = count >= limit;
      existingInput.placeholder = docInputPlaceholder(view, count, limit);
      if (document.activeElement !== existingInput && existingInput.value !== (view.draft || '')) {
        existingInput.value = view.draft || '';
      }
      var sendBar = document.getElementById('doc-send-bar');
      if (sendBar) { sendBar.innerHTML = docSendBarHtml(view); }
      if (forceBottom || view.autoFollow) {
        view.autoFollow = true;
        view.lastProgramScrollAt = Date.now();
        existingMsgs.scrollTop = existingMsgs.scrollHeight;
      } else if (anchor) {
        restoreDocScrollAnchor(existingMsgs, anchor);
      }
      autoGrow(existingInput);
      if (count) { mermaidScan(); }
      if (window.PDDocAssist) { PDDocAssist.onDocChatRender(view); }
      return;
    }

    el.innerHTML = '<div class="pd-doc-toolbar" id="doc-toolbar">' + docToolbarHtml(view) + '</div>' +
      '<div class="pd-doc-scroll" id="doc-msgs">' + docMessagesHtml(view, open) + '</div>' +
      '<div class="pd-doc-compose"><div id="doc-compose-meta">' + docComposeMetaHtml(view) + '</div>' +
      '<div class="pd-doc-attach-actions"><button class="pd-icon-btn" data-act="doc-attach-image" title="' + esc(pdT('上传图片')) + '" aria-label="' + esc(pdT('上传图片')) + '"' + (count >= limit ? ' disabled' : '') + '>' + icon('image', 18) + '</button>' +
      '<button class="pd-icon-btn" data-act="doc-attach-file" title="' + esc(pdT('上传文件')) + '" aria-label="' + esc(pdT('上传文件')) + '"' + (count >= limit ? ' disabled' : '') + '>' + icon('paperclip', 18) + '</button></div>' +
      '<textarea class="pd-input" id="doc-input" rows="3" maxlength="4000" placeholder="' + esc(docInputPlaceholder(view, count, limit)) + '"' +
      (count >= limit ? ' disabled' : '') + '>' + esc(view.draft) + '</textarea>' +
      '<div class="pd-doc-send" id="doc-send-bar">' + docSendBarHtml(view) + '</div></div>' +
      '<input type="file" id="doc-attach-image-input" class="pd-file-input" accept="image/*" tabindex="-1" aria-hidden="true"><input type="file" id="doc-attach-file-input" class="pd-file-input" tabindex="-1" aria-hidden="true">';
    var msgs = document.getElementById('doc-msgs');
    bindDocMsgsScroll(view, msgs);
    if (forceBottom || view.autoFollow !== false) {
      view.autoFollow = true;
      view.lastProgramScrollAt = Date.now();
      msgs.scrollTop = msgs.scrollHeight;
    } else if (typeof view.chatScrollTop === 'number') {
      msgs.scrollTop = view.chatScrollTop;
    }
    autoGrow(document.getElementById('doc-input'));
    if (count) { mermaidScan(); }
    if (window.PDDocAssist) { PDDocAssist.onDocChatRender(view); }
  }

  function docScrollRatio(body) {
    if (!body) { return 0; }
    var max = body.scrollHeight - body.clientHeight;
    return max > 0 ? Math.max(0, Math.min(1, body.scrollTop / max)) : 0;
  }

  function docJumpRatio(ratio) {
    var body = document.getElementById('doc-preview-body');
    if (!body) { return; }
    var max = Math.max(0, body.scrollHeight - body.clientHeight);
    body.scrollTop = Math.max(0, Math.min(max, ratio * max));
  }

  function docJumpHeading(index) {
    var view = documentView;
    var body = document.getElementById('doc-preview-body');
    var h = view && view.toc && view.toc[index];
    if (!body || !h) { return; }
    if (body.classList.contains('pd-doc-web-body')) {
      var frame = document.getElementById('pd-browser-iframe');
      if (frame && frame.contentWindow) {
        try { frame.contentWindow.postMessage({ type: 'pd-web-jump-heading', index: typeof h.webIndex === 'number' ? h.webIndex : index }, '*'); } catch (_) {}
      }
      return;
    }
    if (!h.el) { return; }
    body.scrollTop = Math.max(0, h.el.offsetTop - 16);
    updateDocReadingUI(view, false);
  }

  function docCurrentHeadingIndex(view, body) {
    if (!view || !view.toc || !view.toc.length || !body) { return -1; }
    var top = body.scrollTop + 48;
    var cur = -1;
    for (var i = 0; i < view.toc.length; i++) {
      if (view.toc[i].el && view.toc[i].el.offsetTop <= top) { cur = i; }
    }
    return cur;
  }

  function docOutlineItemsHtml(view, activeIdx) {
    if (!view || !view.toc || !view.toc.length) { return ''; }
    var minLv = view.toc.reduce(function (m, h) { return Math.min(m, h.level); }, 6);
    return view.toc.map(function (h, i) {
      var indent = Math.max(0, h.level - minLv) * 14;
      return '<button class="pd-doc-toc-item' + (i === activeIdx ? ' active' : '') + (h.level === minLv ? ' top' : '') +
        '" style="padding-left:' + (14 + indent) + 'px" data-act="doc-toc-jump" data-i="' + i + '">' + esc(h.text) + '</button>';
    }).join('');
  }

  function syncDocOutlinePanel(view) {
    var panel = document.getElementById('doc-outline');
    var btn = document.getElementById('doc-outline-btn');
    var body = document.getElementById('doc-preview-body');
    var show = !!(view && view.toc && view.toc.length && docOutlineOpen && !isPhoneLayout());
    if (btn) { btn.classList.toggle('active', show); }
    if (!panel) { return; }
    panel.hidden = !show;
    if (!show) { return; }
    var activeIdx = docCurrentHeadingIndex(view, body);
    panel.innerHTML = '<div class="pd-doc-outline-head"><span>' + esc(pdT('目录')) + '</span><span class="pd-muted">' +
      view.toc.length + pdT(' 节') + '</span><button class="pd-icon-btn" data-act="doc-outline-close" title="' + esc(pdT('关闭')) + '" aria-label="' + esc(pdT('关闭')) + '">' + icon('x', 15) + '</button></div>' +
      '<div class="pd-doc-outline-list">' + docOutlineItemsHtml(view, activeIdx) + '</div>';
  }

  function openDocOutlineModal(view) {
    if (!view || !view.toc || !view.toc.length) { toast(pdT('这篇文档没有标题')); return; }
    var activeIdx = docCurrentHeadingIndex(view, document.getElementById('doc-preview-body'));
    modal(pdT('目录') + ' · ' + view.toc.length + pdT(' 节'),
      '<div class="pd-doc-outline-modal">' + docOutlineItemsHtml(view, activeIdx) + '</div>',
      pdH('<button class="pd-btn" data-act="modal-close">关闭</button>'));
  }

  function updateDocReadingUI(view, skipSave) {
    var body = document.getElementById('doc-preview-body');
    if (!body || !view) { return; }
    var ratio = docScrollRatio(body);
    var bar = document.getElementById('doc-progress-bar');
    if (bar) { bar.style.width = (ratio * 100).toFixed(1) + '%'; }
    var pct = document.getElementById('doc-progress-pct');
    if (pct) { pct.textContent = Math.round(ratio * 100) + '%'; }
    var panel = document.getElementById('doc-outline');
    if (panel && !panel.hidden) {
      var activeIdx = docCurrentHeadingIndex(view, body);
      Array.prototype.forEach.call(panel.querySelectorAll('.pd-doc-toc-item'), function (el, i) {
        el.classList.toggle('active', i === activeIdx);
      });
    }
    if (window.PDDocAssist) { PDDocAssist.onScroll(view); }
    if (skipSave || view.restoringScroll) { return; }
    view.scrollTop = body.scrollTop || 0;
    clearTimeout(view.saveTimer);
    view.saveTimer = setTimeout(function () {
      save(docStateKey('pd.docOffset.', view.ws, view.file), view.scrollTop || 0);
    }, 150);
  }

  function docParentDir(file) {
    var i = String(file || '').lastIndexOf('/');
    return i > 0 ? file.slice(0, i) : '';
  }

  function docIsReadableName(name) {
    return TEXT_EXT.test(name) || /\.(pdf|docx|xlsx|pptx|epub)$/i.test(name);
  }

  function docRenderNavFooter(view) {
    var body = document.getElementById('doc-preview-body');
    if (!body || !view || !documentActive(view)) { return; }
    var old = body.querySelector('#doc-nav-footer');
    if (old) { old.remove(); }
    var list = view.siblings || [];
    var idx = -1;
    for (var i = 0; i < list.length; i++) {
      if (list[i].path === view.file) { idx = i; break; }
    }
    if (idx < 0 || list.length <= 1) { return; }
    var prev = idx > 0 ? list[idx - 1] : null;
    var next = idx + 1 < list.length ? list[idx + 1] : null;
    if (!prev && !next) { return; }
    var nav = document.createElement('nav');
    nav.id = 'doc-nav-footer';
    nav.className = 'pd-doc-nav-footer';
    nav.setAttribute('aria-label', pdT('文档切换'));
    nav.innerHTML =
      '<button type="button" class="pd-doc-nav-card prev"' + (prev ? ' data-go="' + esc(documentPageURL(view.ws, prev.path)) + '"' : ' disabled') + '>' +
      icon('chevron-left', 14) +
      '<span class="pd-doc-nav-meta"><span class="pd-doc-nav-k">' + esc(pdT('上一篇')) + '</span>' +
      '<span class="pd-doc-nav-v">' + esc(prev ? prev.name : pdT('已是第一篇')) + '</span></span></button>' +
      '<button type="button" class="pd-doc-nav-card next"' + (next ? ' data-go="' + esc(documentPageURL(view.ws, next.path)) + '"' : ' disabled') + '>' +
      icon('chevron-right', 14) +
      '<span class="pd-doc-nav-meta"><span class="pd-doc-nav-k">' + esc(pdT('下一篇')) + '</span>' +
      '<span class="pd-doc-nav-v">' + esc(next ? next.name : pdT('已是最后一篇')) + '</span></span></button>';
    body.appendChild(nav);
  }

  function docLoadSiblings(view) {
    if (!view || !view.ws || view.ws === 'phone') { return; }
    var dir = docParentDir(view.file);
    api('GET', documentBase(view.ws) + '/list?path=' + encodeURIComponent(dir || '.')).then(function (res) {
      if (!documentActive(view)) { return; }
      var entries = (res && res.entries) || [];
      view.siblings = entries.filter(function (e) {
        return !e.isDir && docIsReadableName(e.name || '');
      });
      docRenderNavFooter(view);
    }).catch(function () {});
  }

  function isProseDocumentFile(file) {
    return /\.(pdf|docx?|pptx?|xlsx?|epub|rtf|odt|txt|log)$/i.test(String(file || ''));
  }

  function looksLikeHeadingLine(line) {
    var s = String(line || '').trim();
    if (!s || s.length > 52) { return 0; }
    var mh = /^(#{1,6})\s+\S/.exec(s);
    if (mh) { return Math.min(6, mh[1].length); }
    if (/^第[一二三四五六七八九十百千0-9]+[章节篇部卷]\b/.test(s)) { return 2; }
    if (/^(chapter|section|part)\s+[0-9ivx]+/i.test(s)) { return 2; }
    if (/^[0-9]+(\.[0-9]+){1,2}\s+\S/.test(s) && !/[。？！；;,.，]$/.test(s)) { return 3; }
    if (/^[一二三四五六七八九十]+[、.]\s*\S/.test(s) && s.length <= 36 && !/[。？！；;,.，]$/.test(s)) { return 3; }
    if (/^[0-9]+\.\s+[^\d]/.test(s) && s.length <= 40 && !/[。？！；;,.，]$/.test(s)) { return 2; }
    return 0;
  }

  function formatPlainDocumentHtml(text) {
    var normalized = String(text || '').replace(/\r\n?/g, '\n');
    var pages = normalized.split('\f');
    var out = [];
    for (var p = 0; p < pages.length; p++) {
      var chunk = pages[p].trim();
      if (!chunk) { continue; }
      if (pages.length > 1) {
        out.push('<div class="pd-doc-page-sep"><span>' + esc(pdT('第 ') + (p + 1) + pdT(' 页')) + '</span></div>');
      }
      var blocks = chunk.split(/\n{2,}/);
      for (var i = 0; i < blocks.length; i++) {
        var blk = blocks[i].trim();
        if (!blk) { continue; }
        var lines = blk.split('\n').map(function (x) { return x.trim(); }).filter(Boolean);
        if (!lines.length) { continue; }
        var curPara = [];
        for (var j = 0; j < lines.length; j++) {
          var lv = looksLikeHeadingLine(lines[j]);
          if (lv > 0) {
            if (curPara.length) {
              out.push('<p>' + esc(curPara.join('\n')) + '</p>');
              curPara = [];
            }
            var hTxt = lines[j].replace(/^#{1,6}\s+/, '');
            var tag = lv <= 2 ? 'h2' : 'h3';
            out.push('<' + tag + '>' + esc(hTxt) + '</' + tag + '>');
          } else {
            curPara.push(lines[j]);
          }
        }
        if (curPara.length) {
          out.push('<p>' + esc(curPara.join('\n')) + '</p>');
        }
      }
    }
    return '<div class="pd-md pd-doc-prose">' + (out.join('') || '<p></p>') + '</div>';
  }

  function renderDocumentPreview(view) {
    var el = view.source;
    if (!el || !documentActive(view)) { return; }
    var raw = documentBase(view.ws) + '/file' + documentQuery(view.file);
    if (route().web === true) {
      // HTML / SVG：与普通文档相同的阅读页外壳，正文用实时渲染浏览器展示，并挂载 AI 增强浮层
      el.innerHTML = '<div class="pd-doc-stage"><div id="doc-preview-body" class="pd-doc-preview-body pd-doc-web-body"><div id="pd-browser-page" class="pd-webpage-browser"></div><div id="pd-web-anno-overlay" class="pd-web-anno-overlay"></div></div><aside id="doc-outline" class="pd-doc-outline" hidden></aside></div>';
      var webBody = el.querySelector('#doc-preview-body');
      view.toc = [];
      view.sourceText = '';
      browserReset();
      renderBrowserUI();
      var isPhoneWs = view.ws.indexOf('@phone:') === 0;
      if (isPhoneWs) {
        var dev = view.ws.slice(7);
        PdI18n.fetch(phoneFileUrlFor(dev, view.file), { credentials: 'same-origin' }).then(function (res) {
          if (!res.ok) { throw new Error(pdT('读取失败')); }
          return res.text();
        }).then(function (text) {
          if (!documentActive(view) || route().web !== true) { return; }
          browserState.tabs = [];
          browserAddTab({ kind: 'html', title: documentName(view.file), html: text });
          renderBrowserUI();
        }).catch(function (er) { if (documentActive(view)) { toast(errText(er, pdT('读取失败'))); } });
      } else {
        browserOpenWsFile(view.ws, view.file, 'html', documentName(view.file));
      }
      if (!isPhoneWs && !isImage(view.file)) {
        api('GET', documentBase(view.ws) + '/document-source' + documentQuery(view.file)).then(function (res) {
          if (documentActive(view) && res && res.text) { view.sourceText = res.text; }
        }).catch(function () {});
      }
      docRenderNavFooter(view);
      docLoadSiblings(view);
      syncDocOutlinePanel(view);
      if (window.PDDocAssist && webBody) { PDDocAssist.onPreviewReady(view, webBody); }
      return;
    }
    if (browserState.tabs.length > 1 || browserState.activeId !== 'tab-0') { browserReset(); }
    if (isImage(view.file)) {
      el.innerHTML = '<div id="doc-preview-body" class="pd-doc-preview-body"><img class="pd-doc-image" alt="' + esc(documentName(view.file)) + '" src="' + esc(raw) + '"></div>';
      view.toc = [];
      view.sourceText = '';
      return;
    }
    el.innerHTML = '<div class="pd-doc-progress"><i id="doc-progress-bar"></i></div>' +
      '<div class="pd-doc-stage"><div id="doc-preview-body" class="pd-doc-preview-body"></div><aside id="doc-outline" class="pd-doc-outline" hidden></aside>' +
      '<div class="pd-doc-pager"><span id="doc-progress-pct">0%</span>' +
      '<button class="pd-icon-btn" data-act="doc-page" data-dir="-1" title="' + esc(pdT('上一页')) + '" aria-label="' + esc(pdT('上一页')) + '">' + icon('chevron-up', 16) + '</button>' +
      '<button class="pd-icon-btn" data-act="doc-page" data-dir="1" title="' + esc(pdT('下一页')) + '" aria-label="' + esc(pdT('下一页')) + '">' + icon('chevron-down', 16) + '</button>' +
      '</div></div>';
    var body = el.querySelector('#doc-preview-body');
    body.addEventListener('scroll', function () { updateDocReadingUI(view, false); });
    body.textContent = pdT('正在读取…');
    var source = documentBase(view.ws) + '/document-source' + documentQuery(view.file);
    api('GET', source).then(function (result) {
      if (!documentActive(view)) { return; }
      view.sourceText = result.text || '';
      if (/\.(md|markdown)$/i.test(view.file)) {
        body.innerHTML = '<div class="pd-md">' + md(result.text, { ws: view.ws, file: view.file }) + '</div>';
        mermaidScan();
      } else if (isProseDocumentFile(view.file)) {
        body.innerHTML = formatPlainDocumentHtml(result.text);
      } else { body.innerHTML = '<pre>' + esc(result.text) + '</pre>'; }
      var headings = body.querySelectorAll('h1,h2,h3,h4,h5,h6');
      view.toc = Array.prototype.map.call(headings, function (h, i) {
        h.id = 'pd-doc-h-' + i;
        return { id: h.id, level: parseInt(h.tagName.slice(1), 10) || 1, text: (h.textContent || '').trim(), el: h };
      }).filter(function (h) { return h.text; });
      docRenderNavFooter(view);
      docLoadSiblings(view);
      syncDocOutlinePanel(view);
      restoreDocScroll(view);
      if (window.PDDocAssist) { PDDocAssist.onPreviewReady(view, body); }
    }).catch(function (er) {
      body.textContent = errText(er, pdT('读取失败'));
      if (window.PDDocAssist && documentActive(view)) { PDDocAssist.onPreviewReady(view, body); }
    });
  }

  function createDocumentChat(view) {
    var payload = { maxTurns: 50 };
    if (view && view.draftSystemPrompt) { payload.systemPrompt = view.draftSystemPrompt; }
    return documentRequest(view, 'POST', '', '', payload).then(function (chat) {
      view.chat = chat;
      if (view) { view.draftSystemPrompt = ''; }
      return loadDocumentHistory(view, false);
    });
  }

  function consumeDocSSE(view, payload) {
    var url = documentBase(view.ws) + '/document-chats/' + encodeURIComponent(view.chat.id) + '/turns' + documentQuery(view.file);
    var controller = new AbortController();
    view.abortController = controller;
    var timeout = setTimeout(function () { controller.abort(); }, 310000);
    return (async function () {
      try {
        var response = await PdI18n.fetch(url, {
          method: 'POST', credentials: 'same-origin', signal: controller.signal, keepAbort: true,
          headers: { 'Content-Type': 'application/json', 'Accept': 'text/event-stream' },
          body: JSON.stringify(payload)
        });
        if (!response.ok) {
          var error = await response.json().catch(function () { return {}; });
          throw Object.assign(new Error(PdI18n.error(error.message) || pdT('无法打开文档对话')), { code: error.code });
        }
        if (!(response.headers.get('Content-Type') || '').includes('text/event-stream')) { view.streamStarted = true; return response.json(); }
        var reader = response.body.getReader(), decoder = new TextDecoder(), buffer = '', event = '', data = [], bytes = 0;
        try {
          while (true) {
            var chunk = await reader.read();
            if (chunk.done) { break; }
            bytes += chunk.value.length;
            if (bytes > 8 * 1024 * 1024) { break; }
            buffer += decoder.decode(chunk.value, { stream: true });
            var newline;
            while ((newline = buffer.indexOf('\n')) !== -1) {
              var line = buffer.slice(0, newline).replace(/\r$/, '');
              buffer = buffer.slice(newline + 1);
              if (line.startsWith('event:')) { event = line.slice(6).trim(); }
              else if (line.startsWith('data:')) { data.push(line.slice(5).replace(/^ /, '')); }
              else if (!line) {
                if (data.length) {
                  var value = JSON.parse(data.join('\n'));
                  if (event === 'start') { view.streamStarted = true; }
                  else if (event === 'done') { view.streamStarted = true; return value; }
                  else if (event === 'interrupted') {
                    view.streamStarted = true;
                    return { __interrupted: true, chat: value && value.chat ? value.chat : null, message: value && value.message ? value.message : '' };
                  }
                  else if (event === 'error') { throw Object.assign(new Error(PdI18n.error(value.message)), { code: value.code }); }
                  else if (event === 'tool') {
                    view.streamStarted = true;
                    var tLabel = value && value.filename ? (pdT('正在查阅同目录文档：') + value.filename + '…') : pdT('正在查阅同目录文档列表…');
                    if (documentActive(view)) {
                      Array.prototype.forEach.call(document.querySelectorAll('.pd-doc-pending .pd-waiting-text, .pd-qai-pending .pd-waiting-text'), function (wt) {
                        wt.textContent = tLabel;
                      });
                    }
                  }
                  else if (event === 'reasoning' || event === 'answer') {
                    view.streamStarted = true;
                    if (!view.pending) { view.pending = { question: payload.question || '', answer: '', reasoning: '' }; }
                    if (payload.resume && event === 'reasoning' && value === view.pending.reasoning) { continue; }
                    if (payload.resume && event === 'answer' && value === view.pending.answer) { continue; }
                    view.pending[event] += value;
                    if (documentActive(view)) {
                      var qaiMsgs = document.getElementById('pd-qai-msgs');
                      if (qaiMsgs) {
                        var qaiPane = event === 'answer' ? qaiMsgs.querySelector('.pd-qai-pending') : qaiMsgs.querySelector('.pd-doc-reasoning[data-pending]');
                        if (qaiPane && event === 'reasoning') { qaiPane.hidden = false; qaiPane = qaiPane.lastElementChild; }
                        if (qaiPane) { qaiPane.textContent = view.pending[event]; }
                        qaiMsgs.scrollTop = qaiMsgs.scrollHeight;
                      }
                      if (route().ask) {
                        var messages = document.getElementById('doc-msgs');
                        if (messages) {
                          var pane = event === 'answer' ? messages.querySelector('.pd-doc-pending') : messages.querySelector('.pd-doc-reasoning[data-pending]');
                          if (pane && event === 'reasoning') { pane.hidden = false; pane = pane.lastElementChild; }
                          if (pane) { pane.textContent = view.pending[event]; }
                          if (event === 'reasoning' && !view.pending.answer) {
                            var ansPane = messages.querySelector('.pd-doc-pending .pd-waiting-text');
                            if (ansPane) { ansPane.textContent = pdT('正在整理回答…'); }
                          }
                          if (view.autoFollow && Date.now() >= docMsgsScrollUntil) {
                            view.lastProgramScrollAt = Date.now();
                            messages.scrollTop = messages.scrollHeight;
                          }
                        }
                      }
                    }
                  }
                }
                event = ''; data = [];
              }
            }
          }
        } finally { await reader.cancel().catch(function () {}); }
        throw new Error(pdT('文档模型未返回可用回答'));
      } catch (error) {
        if (error && error.name === 'AbortError') {
          if (view.interrupting) {
            return { __interrupted: true, chat: null, message: pdT('已打断生成') };
          }
          throw new Error(pdT('文档模型请求超时'));
        }
        if (error && error.code) { throw error; }
        throw new Error(errText(error, pdT('无法打开文档对话')));
      } finally {
        clearTimeout(timeout);
        if (view.abortController === controller) { view.abortController = null; }
      }
    })();
  }

  function streamDocumentQuestion(view, question) {
    return consumeDocSSE(view, { question: question });
  }

  function resumeDocumentQuestion(view) {
    if (!view || !view.chat || view.resuming) { return; }
    view.resuming = true;
    view.pending = { question: view.pending ? view.pending.question : '', reasoning: '', answer: '' };
    consumeDocSSE(view, { resume: true }).then(function (result) {
      if (result && result.__interrupted) {
        if (result.chat) { view.chat = result.chat; }
      } else if (result) {
        view.chat = result;
      }
    }).catch(function (er) {
      if (er && er.code !== 'no_active_run' && er.code !== 'document_chat_interrupted') {
        view.error = errText(er, pdT('无法打开文档对话'));
        view.needsModel = er.code === 'document_ai_not_configured';
      }
    }).finally(function () {
      view.resuming = false;
      finishDocBusy(view);
    });
  }

  /** buildDocQuestionItem：把当前输入框草稿、引用、追问与附件打包为一条可发送或可排队的问题条目 */
  function buildDocQuestionItem(view, raw) {
    var quote = view.quote;
    var question = composeDocQuestion(quote, raw);
    if (view.followUp) {
      question += '\n\n上一轮问题：' + view.followUp.question + '\n上一轮回答：' + view.followUp.answer;
    }
    var attachments = (view.docAttachments || []).slice();
    var extra = attachments.map(function (a) { return '### ' + a.name + '\n' + a.text; }).join('\n\n');
    if (extra) { question += '\n\n附件内容：\n' + extra; }
    return {
      id: 'dq-' + Date.now() + '-' + Math.random().toString(36).slice(2, 7),
      question: question,
      draft: raw,
      quote: quote,
      attachments: attachments,
      followUp: view.followUp || null
    };
  }

  /** startDocQuestionTurn：执行单条文档问答并追踪流式结果，支持打断保留已输出内容 */
  function startDocQuestionTurn(view, item) {
    if (!view || !item || view.busy) { return; }
    view.lastQuestion = item.draft || item.question;
    view.streamStarted = false;
    view.interrupting = false;
    view.autoFollow = true;
    view.pending = { question: item.question, answer: '', reasoning: '' };
    runDocument(view, function () {
      return (view.chat ? Promise.resolve() : createDocumentChat(view)).then(function () {
        return streamDocumentQuestion(view, item.question);
      }).then(function (result) {
        if (result && result.__interrupted) {
          if (result.chat) { view.chat = result.chat; }
          if (!view.skipInterruptToast) { toast(pdT('已打断生成')); }
          view.skipInterruptToast = false;
          return;
        }
        view.chat = result;
      }).catch(function (er) {
        if (!view.streamStarted && !view.draft && !view.quote && (!view.queued || !view.queued.length)) {
          view.draft = item.draft || '';
          if (item.quote) { view.quote = item.quote; }
          if (item.attachments && item.attachments.length && !(view.docAttachments || []).length) {
            view.docAttachments = item.attachments.slice();
          }
          if (item.followUp && !view.followUp) { view.followUp = item.followUp; }
        }
        throw er;
      });
    });
  }

  /** drainDocumentQueue：当前回答结束或被打断后，自动取出下一条排队问题发起对话 */
  function drainDocumentQueue(view) {
    if (!view || view.busy || !view.queued || !view.queued.length) { return; }
    var c = view.chat, limit = c ? c.maxTurns : 50, count = c ? c.turns.length : 0;
    if (count >= limit) { return; }
    var nextItem = view.queued.shift();
    if (nextItem) { startDocQuestionTurn(view, nextItem); }
  }

  /** interruptDocumentQuestion：打断当前正在生成的文档 AI 回答 */
  function interruptDocumentQuestion(view, silent) {
    if (!view || !view.busy) { return Promise.resolve(false); }
    view.interrupting = true;
    view.skipInterruptToast = !!silent;
    if (!view.chat) {
      if (view.abortController) { view.abortController.abort(); }
      return Promise.resolve(true);
    }
    return documentRequest(view, 'POST', view.chat.id, '/interrupt').then(function (res) {
      if (!res || !res.interrupted) {
        if (view.abortController) { view.abortController.abort(); }
      }
      return !!(res && res.interrupted);
    }).catch(function (er) {
      if (view.abortController) { view.abortController.abort(); }
      if (!silent) { toast(errText(er, pdT('打断失败'))); }
      return false;
    });
  }

  function sendDocumentQuestion(view) {
    var input = document.getElementById('doc-input');
    var raw = input ? input.value : (view && view.draft ? view.draft : '');
    if (!view || (!raw.trim() && !view.quote)) { return; }
    var c = view.chat, limit = c ? c.maxTurns : 50, count = c ? c.turns.length : 0;
    if (count >= limit) {
      toast(pdT('已达到对话轮数上限，请新建对话或调整上限'));
      return;
    }
    var item = buildDocQuestionItem(view, raw);
    view.draft = '';
    view.quote = null;
    view.docAttachments = [];
    view.followUp = null;
    if (input) { input.value = ''; autoGrow(input); }
    if (view.busy) {
      if (!view.queued) { view.queued = []; }
      view.queued.push(item);
      view.autoFollow = true;
      renderDocumentChat(view, true);
      return;
    }
    startDocQuestionTurn(view, item);
  }

  function selectedDocChatText() {
    var messages = document.getElementById('doc-msgs');
    var selection = window.getSelection();
    if (!messages || !selection || !selection.rangeCount || selection.isCollapsed) { return ''; }
    var range = selection.getRangeAt(0);
    if (!messages.contains(range.commonAncestorContainer)) { return ''; }
    return String(selection).trim();
  }

  function knowledgeTargetLabel() {
    return pdT('/知识库/（文件名由 AI 生成）');
  }

  function openDocKnowledgeList(view) {
    modal(pdT('关联知识库'),
      '<div class="pd-field"><label for="doc-knowledge-search">' + esc(pdT('搜索知识库')) + '</label>' +
      '<input id="doc-knowledge-search" class="pd-input" placeholder="' + esc(pdT('名称、来源或路径')) + '"></div>' +
      '<div class="pd-muted" style="font-size:0.75rem;margin-bottom:8px">' + esc(pdT('来源：')) + esc(view.file) + '</div>' +
      '<div class="pd-pick-list" id="doc-knowledge-list"><div class="pd-muted">' + esc(pdT('正在读取…')) + '</div></div>',
      pdH('<button class="pd-btn" data-act="modal-close">关闭</button><button class="pd-btn pd-btn-primary" id="doc-knowledge-new">') + esc(pdT('新建知识库')) + '</button>');
    var list = document.getElementById('doc-knowledge-list');
    var search = document.getElementById('doc-knowledge-search');
    var timer = 0;
    function load() {
      var q = search ? search.value.trim() : '';
      list.innerHTML = pdH('<div class="pd-muted">正在读取…</div>');
      var url = documentBase(view.ws) + '/knowledge?source=' + encodeURIComponent(view.file) + (q ? '&q=' + encodeURIComponent(q) : '');
      api('GET', url).then(function (docs) {
        if (!list.isConnected) { return; }
        if (!docs || !docs.length) {
          list.innerHTML = pdH('<div class="pd-empty">没有关联的知识库</div>');
          return;
        }
        list.innerHTML = docs.map(function (doc) {
          var path = String(doc.path || '');
          var name = String(doc.name || path.split('/').pop());
          var source = String(doc.sourcePath || view.file);
          return '<button class="pd-pick-row" data-go="' + esc(documentURL(view.ws, path)) + '">' +
            '<span class="pd-row-avatar">' + icon('book-open', 17) + '</span><span class="pd-row-main"><span class="pd-row-title">' + esc(name) + '</span>' +
            '<span class="pd-row-sub">' + esc(pdT('来源：') + source + ' · ' + path) + '</span></span></button>';
        }).join('');
      }).catch(function (er) {
        if (list.isConnected) { list.innerHTML = '<div class="pd-warn">' + esc(errText(er, pdT('读取失败'))) + '</div>'; }
      });
    }
    if (search) {
      search.oninput = function () {
        clearTimeout(timer);
        timer = setTimeout(load, 250);
      };
    }
    document.getElementById('doc-knowledge-new').onclick = function () {
      closeModal();
      openDocKnowledgeModal(view);
    };
    load();
  }

  function openDocKnowledgeModal(view) {
    if (!view || !view.chat || !view.chat.turns || !view.chat.turns.length) {
      toast(pdT('当前文档对话还没有内容'));
      return;
    }
    var selected = selectedDocChatText() || view.knowledgeSelection || '';
    modal(pdT('整理为知识库'),
      '<div class="pd-field"><label for="doc-knowledge-source">' + esc(pdT('整理内容')) + '</label>' +
      '<div class="pd-muted" style="font-size:0.75rem;margin-bottom:6px">' + esc(pdT('先在上面的问答中选中部分内容；也可以在下面修改。')) + '</div>' +
      '<textarea id="doc-knowledge-source" class="pd-input" style="height:180px;padding:8px 10px;resize:vertical" maxlength="64000" placeholder="' + esc(pdT('只整理这里的内容')) + '">' + esc(selected) + '</textarea></div>' +
      '<div class="pd-field"><label for="doc-knowledge-prompt">' + esc(pdT('补充要求（可留空）')) + '</label>' +
      '<textarea id="doc-knowledge-prompt" class="pd-input" style="height:80px;padding:8px 10px;resize:vertical" maxlength="4000" placeholder="' + esc(pdT('例如：按主题整理')) + '"></textarea></div>' +
      '<div class="pd-muted" style="font-size:0.75rem">' + esc(pdT('保存到：')) + esc(knowledgeTargetLabel(view.file)) + '</div>',
      pdH('<button class="pd-btn" data-act="modal-close">取消</button><button class="pd-btn pd-btn-primary" id="doc-knowledge-create">') + esc(pdT('生成文档')) + '</button>');
    var create = document.getElementById('doc-knowledge-create');
    create.onclick = function () {
      var sourceText = ((document.getElementById('doc-knowledge-source') || {}).value || '').trim();
      var prompt = ((document.getElementById('doc-knowledge-prompt') || {}).value || '').trim();
      if (!sourceText) { toast(pdT('请先选中要整理的内容')); return; }
      closeModal();
      runDocument(view, function () {
        return api('POST', documentBase(view.ws) + '/document-chats/' + encodeURIComponent(view.chat.id) + '/knowledge' + documentQuery(view.file), {
          prompt: prompt,
          sourceText: sourceText
        }).then(function (result) {
          view.knowledgeSelection = '';
          openDocKnowledgeResult(view, result || {});
        });
      });
    };
  }

  function openDocKnowledgeResult(view, result) {
    var createdPath = String(result.path || '');
    modal(pdT('知识库已生成'),
      '<div class="pd-field"><label>' + esc(pdT('文件路径')) + '</label><div class="pd-mono pd-muted">' + esc(createdPath) + '</div></div>',
      pdH('<button class="pd-btn" data-act="modal-close">稍后</button><button class="pd-btn pd-btn-primary" id="doc-knowledge-open">') + esc(pdT('打开知识库')) + '</button>');
    var open = document.getElementById('doc-knowledge-open');
    open.onclick = function () {
      closeModal();
      if (createdPath) { location.hash = documentURL(view.ws, createdPath); }
    };
  }

  function uploadDocAttachment(view, file) {
    if (!view || !file || view.busy) { return; }
    var form = new FormData();
    form.append('file', file, file.name);
    toast(pdT('正在解析附件…'));
    PdI18n.fetch(documentBase(view.ws) + '/document-extract', {method: 'POST', body: form, credentials: 'same-origin'}).then(function (res) {
      return res.text().then(function (text) {
        var data = {};
        try { data = text ? JSON.parse(text) : {}; } catch (_) {}
        if (!res.ok) { throw new Error(PdI18n.error(data.message) || pdT('附件解析失败')); }
        return data;
      });
    }).then(function (data) {
      view.docAttachments = view.docAttachments || [];
      view.docAttachments.push({name: data.name || file.name, text: data.text || ''});
      if (documentActive(view) && route().ask) { renderDocumentChat(view); }
    }).catch(function (er) { toast(errText(er, pdT('附件解析失败'))); });
  }

  function docPromptPresets() {
    return (host && host.config && host.config.documentAI && host.config.documentAI.promptPresets) || [];
  }

  function docPromptLabel(prompt) {
    var p = String(prompt || '').trim();
    if (!p) { return pdT('提示词预设'); }
    var hit = docPromptPresets().filter(function (x) { return String(x.prompt || '').trim() === p; })[0];
    return hit ? hit.name : pdT('自定义提示词');
  }

  function saveDocPromptPresets(nextPresets, nextDefaultPrompt) {
    var ai = (host && host.config && host.config.documentAI) || {};
    var body = {
      endpoint: ai.endpoint || '',
      model: ai.model || '',
      format: ai.format || 'chat_completions',
      key: '',
      contextTurns: ai.contextTurns || 20,
      promptPresets: nextPresets
    };
    if (nextDefaultPrompt !== undefined) { body.systemPrompt = nextDefaultPrompt; }
    return api('PUT', P + '/api/document-ai', body).then(function () { return loadHost(); });
  }

  function openDocPromptModal(view) {
    var c = view.chat;
    var currentPrompt = c ? (c.systemPrompt || '') : (view.draftSystemPrompt || '');
    var presets = docPromptPresets();
    var presetBtns = presets.map(function (p) {
      var active = String(p.prompt || '').trim() === currentPrompt.trim();
      return '<div class="pd-ai-preset-row">' +
        '<button class="pd-doc-note-main" data-act="doc-prompt-pick" data-id="' + esc(p.id) + '">' +
        icon(active ? 'check' : 'sparkles', 15) +
        '<span class="pd-row-main"><span class="pd-ai-preset-name">' + esc(p.name) + '</span>' +
        '<span class="pd-ai-preset-desc">' + esc(p.prompt) + '</span></span></button></div>';
    }).join('');
    modal(pdT('文档 AI 系统提示词'),
      (presets.length ? '<div class="pd-field"><label>' + esc(pdT('已保存预设（点击应用）')) + '</label><div class="pd-card pd-ai-preset-list" style="max-height:180px;overflow-y:auto">' + presetBtns + '</div></div>' : '') +
      '<div class="pd-field"><div class="pd-field-label-row"><label for="doc-prompt-text">' + esc(pdT('当前对话系统提示词')) + '</label>' +
      '<button type="button" class="pd-link" data-act="doc-prompt-reset">' + esc(pdT('恢复默认')) + '</button></div>' +
      '<textarea id="doc-prompt-text" class="pd-input" style="height:132px;padding:8px 10px;resize:vertical" maxlength="8000" placeholder="' + esc(pdT('留空使用 AI 配置里的默认系统提示词（默认支持围绕文档学习探索与知识扩展）')) + '">' + esc(currentPrompt) + '</textarea></div>',
      '<button class="pd-btn" data-act="doc-prompt-save-preset">' + icon('plus', 15) + esc(pdT('存为预设')) + '</button>' +
      '<button class="pd-btn" data-act="modal-close">' + esc(pdT('取消')) + '</button>' +
      '<button class="pd-btn pd-btn-primary" data-act="doc-prompt-apply">' + esc(pdT('应用')) + '</button>');
  }

  function documentSettings(view) {
    var c = view.chat;
    if (!c) { return; }
    var presets = docPromptPresets();
    var presetOptions = '<option value="">' + esc(pdT('选择预设填入…')) + '</option>' + presets.map(function (p) {
      return '<option value="' + esc(p.id) + '"' + (String(p.prompt || '').trim() === String(c.systemPrompt || '').trim() ? ' selected' : '') + '>' + esc(p.name) + '</option>';
    }).join('');
    modal(pdT('对话设置'), pdH('<div class="pd-field"><label for="doc-title">对话名称</label><input id="doc-title" class="pd-input" maxlength="100" value="') + esc(c.title) +
      pdH('"></div><div class="pd-field"><label for="doc-limit">最大对话轮数（1–50）</label><input id="doc-limit" class="pd-input" type="number" min="1" max="50" value="') +
      c.maxTurns + '"></div>' +
      (presets.length ? '<div class="pd-field"><label for="doc-settings-preset">' + esc(pdT('系统提示词预设')) + '</label><select id="doc-settings-preset" class="pd-input">' + presetOptions + '</select></div>' : '') +
      '<div class="pd-field"><label for="doc-settings-prompt">' + esc(pdT('系统提示词')) + '</label>' +
      '<textarea id="doc-settings-prompt" class="pd-input" style="height:110px;padding:8px 10px;resize:vertical" maxlength="8000" placeholder="' + esc(pdT('留空使用 AI 配置中的默认提示词')) + '">' + esc(c.systemPrompt || '') + '</textarea></div>',
      pdH('<button class="pd-btn" data-act="modal-close">取消</button><button class="pd-btn pd-btn-primary" data-act="doc-settings-save">保存</button>'));
  }

  function openDocNotesModal(view) {
    var list = docNotesLoad(view.ws, view.file);
    var rows = list.length ? '<div class="pd-pick-list">' + list.map(function (it) {
      var isBm = it.kind === 'bookmark';
      var pct = Math.round((it.scrollRatio || 0) * 100) + '%';
      return '<div class="pd-pick-row pd-doc-note-row">' +
        '<button class="pd-doc-note-main" data-act="doc-note-jump" data-id="' + esc(it.id) + '">' +
        icon(isBm ? 'bookmark' : 'message-square-text', 16) +
        '<span class="pd-row-main"><span class="pd-row-line"><span class="pd-row-title">' + esc(isBm ? (it.title || pdT('书签')) : pdT('评论')) + '</span><span class="pd-row-time">' + pct + '</span></span>' +
        '<span class="pd-row-sub">' + esc(isBm ? pdT('阅读位置') : (it.body || '')) + '</span></span></button>' +
        '<button class="pd-icon-btn" data-act="doc-note-edit" data-id="' + esc(it.id) + '" title="' + esc(pdT('编辑')) + '" aria-label="' + esc(pdT('编辑')) + '">' + icon('pencil', 14) + '</button>' +
        '<button class="pd-icon-btn" data-act="doc-note-del" data-id="' + esc(it.id) + '" title="' + esc(pdT('删除')) + '" aria-label="' + esc(pdT('删除')) + '">' + icon('trash', 14) + '</button></div>';
    }).join('') + '</div>' : '<div class="pd-empty">' + esc(pdT('这份文档还没有书签或评论')) + '</div>';
    modal(pdT('书签与评论'),
      '<div class="pd-actions" style="justify-content:flex-end">' +
      '<button class="pd-btn" data-act="doc-note-add" data-kind="bookmark">' + icon('bookmark', 15) + esc(pdT('添加书签')) + '</button>' +
      '<button class="pd-btn" data-act="doc-note-add" data-kind="comment">' + icon('message-square-plus', 15) + esc(pdT('添加评论')) + '</button></div>' + rows,
      pdH('<button class="pd-btn" data-act="modal-close">关闭</button>'));
  }

  function addDocNote(view, kind) {
    var isBm = kind === 'bookmark';
    var ratio = docScrollRatio(document.getElementById('doc-preview-body'));
    modal(isBm ? pdT('书签名称') : pdT('写下评论'),
      isBm ? '<div class="pd-field"><label for="doc-note-val">' + esc(pdT('书签名称')) + '</label><input id="doc-note-val" class="pd-input" value="' + esc(pdT('书签')) + '"></div>'
        : '<div class="pd-field"><label for="doc-note-val">' + esc(pdT('写下评论')) + '</label><textarea id="doc-note-val" class="pd-input" style="height:120px;padding:8px 10px;resize:vertical"></textarea></div>',
      '<button class="pd-btn" data-act="doc-notes">' + esc(pdT('取消')) + '</button>' +
      '<button class="pd-btn pd-btn-primary" data-act="doc-note-save" data-kind="' + kind + '" data-ratio="' + ratio + '">' + esc(pdT('保存')) + '</button>');
  }

  function editDocNote(view, id) {
    var list = docNotesLoad(view.ws, view.file);
    var it = list.filter(function (x) { return x.id === id; })[0];
    if (!it) { return; }
    var isBm = it.kind === 'bookmark';
    modal(isBm ? pdT('书签名称') : pdT('编辑评论'),
      isBm ? '<div class="pd-field"><label for="doc-note-val">' + esc(pdT('书签名称')) + '</label><input id="doc-note-val" class="pd-input" value="' + esc(it.title || '') + '"></div>'
        : '<div class="pd-field"><label for="doc-note-val">' + esc(pdT('编辑评论')) + '</label><textarea id="doc-note-val" class="pd-input" style="height:120px;padding:8px 10px;resize:vertical">' + esc(it.body || '') + '</textarea></div>',
      '<button class="pd-btn" data-act="doc-notes">' + esc(pdT('取消')) + '</button>' +
      '<button class="pd-btn pd-btn-primary" data-act="doc-note-save" data-id="' + esc(id) + '">' + esc(pdT('保存')) + '</button>');
  }

  function sendDocumentToSession(view) {
    var list = sessions.filter(function (s) { return !hiddenSess[s.id] && s.workspaceId === view.ws && isAgent(s); })
      .sort(function (a, b) { return (b.updatedAt || 0) - (a.updatedAt || 0); });
    if (!list.length) { toast(pdT('这个工作区还没有 Agent 会话')); return; }
    modal(pdT('发给哪个会话'), '<div class="pd-pick-list">' + list.map(function (s) {
      return '<button class="pd-pick-row" data-act="doc-send-pick" data-sid="' + esc(s.id) + '">' + avatarHtml(s.kind, true) +
        '<span class="pd-row-main"><span class="pd-row-title">' + esc(title(s)) + '</span></span></button>';
    }).join('') + '</div>', pdH('<button class="pd-btn" data-act="modal-close">取消</button>'));
  }

  function documentAction(act, t) {
    var view = documentView;
    if (act === 'doc-unpin') { toggleFilePin(t.dataset.ws, t.dataset.path, false); return true; }
    if (act === 'doc-file-pin') { toggleFilePin(t.dataset.ws, t.dataset.path, !pinnedFile(t.dataset.ws, t.dataset.path), t.dataset.dir === '1').then(function () {
      if (t.isConnected) { t.innerHTML = pinLabel(t.dataset.ws, t.dataset.path); }
    }); return true; }
    if (!view || !documentActive(view) || act.indexOf('doc-') !== 0) { return false; }
    switch (act) {
      case 'doc-open-folder': {
        var dir = docParentDir(view.file);
        var phoneWs2 = view.ws.indexOf('@phone:') === 0;
        ph.kind = phoneWs2 ? 'phone' : 'ws';
        ph.ws = phoneWs2 ? '' : view.ws;
        ph.dev = phoneWs2 ? view.ws.slice(7) : '';
        ph.path = dir;
        ph.startPath = '';
        ph.entries = [];
        ph.error = '';
        ph.from = '';
        ph.picked = true;
        location.hash = 'discover';
        fsLoad();
        break;
      }
      case 'doc-pin': toggleFilePin(view.ws, view.file, !pinnedFile(view.ws, view.file)); break;
      case 'doc-anno-auto-toggle': if (window.PDDocAssist) { PDDocAssist.toggleAutoOnFirstOpen(view); } break;
      case 'doc-anno-dbl-toggle': if (window.PDDocAssist) { PDDocAssist.toggleExplainOnDoubleTap(view); } break;
      case 'doc-edit': editTextFile(view.file, view.ws); break;
      case 'doc-outline':
        if (!view.toc || !view.toc.length) { toast(pdT('这篇文档没有标题')); break; }
        if (isPhoneLayout()) { openDocOutlineModal(view); }
        else { docOutlineOpen = !docOutlineOpen; save('pd.docOutlineOpen', docOutlineOpen); syncDocOutlinePanel(view); }
        break;
      case 'doc-outline-close':
        docOutlineOpen = false;
        save('pd.docOutlineOpen', false);
        syncDocOutlinePanel(view);
        break;
      case 'doc-toc-jump':
        closeModal();
        docJumpHeading(+t.dataset.i);
        break;
      case 'doc-page': {
        var b = document.getElementById('doc-preview-body');
        if (b && b.classList.contains('pd-doc-web-body')) {
          var wf = document.getElementById('pd-browser-iframe');
          if (wf && wf.contentWindow) {
            try { wf.contentWindow.postMessage({ type: 'pd-web-scroll-by', deltaY: (+t.dataset.dir || 1) * Math.max(180, b.clientHeight - 80) }, '*'); } catch (_) {}
          }
          break;
        }
        if (b) { b.scrollBy({ top: (+t.dataset.dir || 1) * Math.max(120, b.clientHeight - 48), behavior: 'smooth' }); }
        break;
      }
      case 'doc-fullscreen':
        toggleDocFullscreen();
        break;
      case 'doc-notes': openDocNotesModal(view); break;
      case 'doc-note-add': addDocNote(view, t.dataset.kind); break;
      case 'doc-note-edit': editDocNote(view, t.dataset.id); break;
      case 'doc-note-save': {
        var val = (document.getElementById('doc-note-val') || {}).value || '';
        var list = docNotesLoad(view.ws, view.file);
        if (t.dataset.id) {
          list = list.map(function (x) {
            if (x.id !== t.dataset.id) { return x; }
            if (x.kind === 'bookmark') { x.title = val.trim() || pdT('书签'); }
            else { if (!val.trim()) { return null; } x.body = val.trim(); }
            return x;
          }).filter(Boolean);
        } else {
          var isBm = t.dataset.kind === 'bookmark';
          if (!isBm && !val.trim()) { toast(pdT('内容不能为空')); break; }
          list.unshift({
            id: Date.now().toString(36) + '-' + Math.random().toString(36).slice(2, 6),
            kind: t.dataset.kind,
            title: isBm ? (val.trim() || pdT('书签')) : '',
            body: isBm ? '' : val.trim(),
            scrollRatio: parseFloat(t.dataset.ratio || '0') || 0,
            createdAt: Date.now()
          });
        }
        docNotesSave(view.ws, view.file, list);
        openDocNotesModal(view);
        break;
      }
      case 'doc-note-del': {
        var next = docNotesLoad(view.ws, view.file).filter(function (x) { return x.id !== t.dataset.id; });
        docNotesSave(view.ws, view.file, next);
        openDocNotesModal(view);
        break;
      }
      case 'doc-note-jump': {
        var note = docNotesLoad(view.ws, view.file).filter(function (x) { return x.id === t.dataset.id; })[0];
        closeModal();
        if (note) { docJumpRatio(note.scrollRatio || 0); }
        break;
      }
      case 'doc-send-pick': {
        var sid0 = t.dataset.sid;
        closeModal();
        if (sid0) {
          saveDraft(sid0, pdT('请查看工作区文件 `ZX0XZ` ', [view.file]));
          location.hash = 'chat/' + encodeURIComponent(sid0);
        }
        break;
      }
      case 'doc-more': {
        var rect = t.getBoundingClientRect();
        var readOnly = (wsById(view.ws) || {}).readOnly || (host && !host.config.features.fileEdit);
        var items = [['refresh', pdT('刷新'), false, 'refresh-cw']];
        if (TEXT_EXT.test(view.file) && wsById(view.ws)) {
          items.push(['edit', readOnly ? pdT('以纯文本查看源文件') : pdT('查看或编辑源文件'), false, 'file-code']);
        }
        items.push(['download', pdT('下载'), false, 'download'], ['reveal', pdT('在访达中显示'), false, 'folder-open']);
        if (view.ws && view.ws !== 'phone') { items.push(['send', pdT('发给会话'), false, 'send']); }
        popMenu(rect.right - 190, rect.bottom + 4, items).then(function (k) {
          if (k === 'refresh') { view.source = null; renderDocument(route()); }
          else if (k === 'edit') { editTextFile(view.file, view.ws); }
          else if (k === 'download') {
            var a = document.createElement('a');
            a.href = documentBase(view.ws) + '/file' + documentQuery(view.file) + '&download=1';
            a.download = documentName(view.file);
            document.body.appendChild(a); a.click(); a.remove();
          }
          else if (k === 'reveal' && !computerId) { api('POST', '/admin/api/open', { which: 'wsfile', id: view.ws, path: view.file, reveal: true }).catch(function (er) { toast(er.message); }); }
          else if (k === 'send') { sendDocumentToSession(view); }
        });
        break;
      }
      case 'doc-quote-clear':
        view.quote = null;
        renderDocumentChat(view);
        break;
      case 'doc-attach-image': {
        var imageInput = document.getElementById('doc-attach-image-input');
        if (imageInput) {
          imageInput.onchange = function () { var file = imageInput.files[0]; if (file) { uploadDocAttachment(view, file); } };
          imageInput.click();
        }
        break;
      }
      case 'doc-attach-file': {
        var fileInput = document.getElementById('doc-attach-file-input');
        if (fileInput) {
          fileInput.onchange = function () { var file = fileInput.files[0]; if (file) { uploadDocAttachment(view, file); } };
          fileInput.click();
        }
        break;
      }
      case 'doc-attach-remove':
        view.docAttachments.splice(+t.dataset.i, 1);
        renderDocumentChat(view);
        break;
      case 'doc-copy-turn': {
        var turnCopy = (view.chat && view.chat.turns) ? view.chat.turns[+t.dataset.turn] : null;
        if (turnCopy) { copyText(turnCopy.answer || ''); }
        break;
      }
      case 'doc-copy-question': {
        var turnQ = (view.chat && view.chat.turns) ? view.chat.turns[+t.dataset.turn] : null;
        if (turnQ) { copyText(turnQ.question || ''); }
        break;
      }
      case 'doc-delete-turn': {
        var delIdx = +t.dataset.turn;
        if (!view.chat || !(delIdx >= 0)) { break; }
        confirmBox(pdT('删除这条问答？'), pdT('删除后这条问答会从该文档的 AI 会话中移除。'), pdT('删除'), function () {
          if (!view.chat || !documentActive(view)) { return; }
          runDocument(view, function () {
            return documentRequest(view, 'DELETE', view.chat.id, '/turns/' + delIdx).then(function (chat) {
              view.chat = chat;
              renderDocumentChat(view);
            });
          });
        });
        break;
      }
      case 'doc-follow-turn': {
        var turnFollow = (view.chat && view.chat.turns) ? view.chat.turns[+t.dataset.turn] : null;
        if (turnFollow) {
          view.followUp = {question: turnFollow.question || '', answer: turnFollow.answer || ''};
          var followInput = document.getElementById('doc-input');
          if (followInput) {
            followInput.value = pdT('请继续深入解释上面的回答。');
            view.draft = followInput.value;
            followInput.focus();
            autoGrow(followInput);
          }
        }
        break;
      }
      case 'doc-send': sendDocumentQuestion(view); break;
      case 'doc-interrupt': interruptDocumentQuestion(view, false); break;
      case 'doc-q-cancel': {
        var qidCancel = t.dataset.qid || '';
        view.queued = (view.queued || []).filter(function (q) { return q.id !== qidCancel; });
        renderDocumentChat(view);
        break;
      }
      case 'doc-q-edit': {
        var qidEdit = t.dataset.qid || '', pickedEdit = null;
        view.queued = (view.queued || []).filter(function (q) {
          if (q.id === qidEdit) { pickedEdit = q; return false; }
          return true;
        });
        if (pickedEdit) {
          view.draft = pickedEdit.draft || '';
          view.quote = pickedEdit.quote || null;
          view.docAttachments = (pickedEdit.attachments || []).slice();
          view.followUp = pickedEdit.followUp || null;
          renderDocumentChat(view);
          var editInput = document.getElementById('doc-input');
          if (editInput) { editInput.value = view.draft; editInput.focus(); autoGrow(editInput); }
        }
        break;
      }
      case 'doc-q-force': {
        var qidForce = t.dataset.qid || '', pickedForce = null, restQueue = [];
        (view.queued || []).forEach(function (q) {
          if (!pickedForce && q.id === qidForce) { pickedForce = q; } else { restQueue.push(q); }
        });
        if (pickedForce) {
          // 把目标排队问题提前到队首，打断当前生成后由 drainDocumentQueue 立即续发
          view.queued = [pickedForce].concat(restQueue);
          view.autoFollow = true;
          if (view.busy) {
            interruptDocumentQuestion(view, true);
          } else {
            drainDocumentQueue(view);
          }
        }
        break;
      }
      case 'doc-retry': {
        var retryInput = document.getElementById('doc-input');
        if (retryInput && view.lastQuestion) {
          retryInput.value = view.lastQuestion;
          view.draft = view.lastQuestion;
          sendDocumentQuestion(view);
        }
        break;
      }
      case 'doc-knowledge': openDocKnowledgeList(view); break;
      case 'doc-new':
        view.queued = [];
        view.autoFollow = true;
        runDocument(view, function () { return createDocumentChat(view); });
        break;
      case 'doc-prompt': openDocPromptModal(view); break;
      case 'doc-prompt-pick': {
        var picked = docPromptPresets().filter(function (p) { return p.id === t.dataset.id; })[0];
        var box = document.getElementById('doc-prompt-text');
        if (picked && box) { box.value = picked.prompt; }
        break;
      }
      case 'doc-prompt-reset': {
        var boxR = document.getElementById('doc-prompt-text');
        if (boxR) { boxR.value = ''; }
        break;
      }
      case 'doc-prompt-save-preset': {
        var curTxt = (document.getElementById('doc-prompt-text') || {}).value || '';
        if (!curTxt.trim()) { toast(pdT('请先填写系统提示词内容')); break; }
        openDocPresetEditor(null, curTxt.trim(), function () { openDocPromptModal(view); });
        break;
      }
      case 'doc-prompt-apply': {
        var nextSys = ((document.getElementById('doc-prompt-text') || {}).value || '').trim();
        closeModal();
        if (!view.chat) {
          view.draftSystemPrompt = nextSys;
          renderDocumentChat(view);
        } else {
          runDocument(view, function () {
            return documentRequest(view, 'PATCH', view.chat.id, '', {
              title: view.chat.title,
              maxTurns: view.chat.maxTurns,
              systemPrompt: nextSys
            }).then(function (c) {
              view.chat = c;
            });
          });
        }
        break;
      }
      case 'doc-settings': documentSettings(view); break;
      case 'doc-settings-save':
        var limit = Number(document.getElementById('doc-limit').value);
        var title = document.getElementById('doc-title').value;
        var sysPromptVal = (document.getElementById('doc-settings-prompt') || {}).value || '';
        if (!Number.isInteger(limit) || limit < 1 || limit > 50) { toast(pdT('请输入 1 到 50 之间的整数')); break; }
        closeModal();
        runDocument(view, function () {
          return documentRequest(view, 'PATCH', view.chat.id, '', { maxTurns: limit, title: title, systemPrompt: sysPromptVal.trim() }).then(function (c) {
            view.chat = c;
            return loadDocumentHistory(view, false);
          });
        });
        break;
      case 'doc-delete':
        confirmBox(pdT('删除这条文档对话？'), pdT('此对话的问答记录将被清除。'), pdT('删除'), function () {
          runDocument(view, function () {
            return documentRequest(view, 'DELETE', view.chat.id).then(function () {
              view.chat = null;
              return loadDocumentHistory(view, true);
            });
          });
        });
        break;
      default: return false;
    }
    return true;
  }

  /* ---------- 聊天窗口 ---------- */

  function renderChat() {
    var el = document.getElementById('main');
    var r = route(), s = session(r.sid);
    PDX.detachTerminal();
    if (s && s.kind === 'terminal') {
      promptHistory = { sid: '', items: [], index: 0, draft: '' };
      el.innerHTML = PDX.terminalHtml(s);
      PDX.attachTerminal(s);
      return;
    }
    if (!s) {
      promptHistory = { sid: '', items: [], index: 0, draft: '' };
      el.innerHTML = '<div class="pd-empty-main"><div class="pd-empty-box">' +
        '<div class="pd-empty-ico">' + icon('message-circle', 22) + '</div>' +
        '<div class="pd-empty-title">' + esc(pdT('开始对话')) + '</div>' +
        '<div class="pd-empty-acts"><button class="pd-btn pd-btn-primary" data-act="new">' + icon('plus', 15) + esc(pdT('新建会话')) + '</button></div>' +
        '</div></div>';
      return;
    }
    if (browserState.autoPending[s.id] && browserState.autoDone[s.id] !== browserState.autoPending[s.id]) { scheduleAutoPreview(s.id); }
    var isAI = s.kind === 'ai';
    var aiCfg = host && host.config && host.config.documentAI;
    var aiReady = !!(aiCfg && aiCfg.endpoint && aiCfg.model);
    var aiBanner = isAI && !aiReady ? '<div class="pd-ai-banner">' + icon('sparkles', 16) + '<span>' + esc(pdT('尚未配置 AI 模型服务，请先完成 AI 配置')) + '</span><button class="pd-btn pd-btn-primary" data-go="settings/documentAI">' + esc(pdT('前往 AI 配置')) + '</button></div>' : '';
    var composer = s.kind === 'terminal' ? pdH('<div class="pd-sys" style="margin:16px">终端请在手机上使用</div>') :
      '<div class="pd-composer pd-drop"><div class="pd-tools">' +
      (isAI ? '' : pdH('<button class="pd-icon-btn" data-act="attach" title="发送文件" aria-label="发送文件">') + icon('folder', 20) + '</button>' +
      pdH('<button class="pd-icon-btn" data-act="attach-image" title="发送图片" aria-label="发送图片">') + icon('image', 20) + '</button>') +
      pdH('<button class="pd-icon-btn" data-act="prompt-pick" title="提示词" aria-label="提示词">') + icon('book-marked', 20) + '</button>' +
      '</div><div class="pd-cmds" id="cmds" hidden></div><div class="pd-pending" id="chosen"></div><div class="pd-pending" id="pending"></div><textarea id="input" placeholder="' + (isAgent(s) ? pdT('输入 / 查看指令') : (isAI ? pdT('输入消息，开始多轮 AI 对话…') : '')) + '"></textarea>' +
      '<div class="pd-composer-foot"><span class="pd-hint">' + esc(pdT('Enter 发送，Shift + Enter 换行')) + '</span><div class="pd-prompt-history" id="prompt-history" hidden></div><div class="pd-composer-actions">' +
      ((isAgent(s) || isAI) ? '<button class="pd-btn pd-interrupt-btn" id="interrupt-btn" data-act="interrupt" title="' + esc(pdT('打断当前执行')) + '"' + (s.state === 'running' || s.state === 'awaiting' ? '' : ' hidden') + '>' + icon('square', 14) + esc(pdT('打断执行')) + '</button>' : '') +
      pdH('<button class="pd-btn pd-btn-primary" id="send" data-act="send" disabled>发送</button></div></div>') +
      '<input type="file" id="file-any" class="pd-file-input" multiple tabindex="-1" aria-hidden="true"><input type="file" id="file-img" class="pd-file-input" accept="image/*" multiple tabindex="-1" aria-hidden="true"></div>';
    el.innerHTML = pdH('<header class="pd-head" id="head"></header><div class="pd-msgs" id="msgs"><div class="pd-empty">正在加载…</div></div>') + aiBanner + composer;
    var msgsBind = document.getElementById('msgs');
    if (msgsBind) {
      var markScroll = function () { msgsScrollUntil = Date.now() + 220; flushChatAfterScroll(); };
      msgsBind.addEventListener('scroll', function () { markScroll(); if (msgsBind.scrollTop <= 80) { loadEarlierLog(s.id); } }, { passive: true });
      msgsBind.addEventListener('wheel', markScroll, { passive: true });
      msgsBind.addEventListener('touchmove', markScroll, { passive: true });
    }
    renderHead();
    renderPending();
    renderChosen();
    // 接入过电脑上的会话时，补上电脑上新增的对话
    if (isAgent(s)) { api('POST', P + '/api/sessions/' + encodeURIComponent(s.id) + '/sync').catch(function () {}); }
    var draft = load('pd.draft', {})[s.id];
    var input = document.getElementById('input');
    promptHistory = { sid: '', items: [], index: 0, draft: '' };
    if (input) { input.value = draft || ''; syncSend(); autoGrow(input); input.focus(); }
    renderPromptHistory();
    var existingLg = logs[s.id], cachedSnap = !existingLg || !existingLg.loaded ? readLogSnap(s.id) : null;
    if (!existingLg && cachedSnap && cachedSnap.events.length) {
      existingLg = logs[s.id] = { events: cachedSnap.events, last: cachedSnap.last || 0, loaded: true, fromCache: true };
    }
    if (existingLg && existingLg.events.length) { renderMsgs(true); }
    loadLog(s.id).then(function () { if (route().sid === s.id) { renderMsgs(true); } }).catch(function (e) { toast(e.message); });
  }

  function renderHead() {
    var el = document.getElementById('head');
    var s = session(route().sid);
    if (!el || !s) { return; }
    var sub = [];
    if (isAgent(s)) {
      if (s.state === 'running') { sub.push(pdT('执行中')); } else if (s.state === 'awaiting') { sub.push(pdT('等待你确认')); }
      if (s.provider && providerNames[s.provider]) { sub.push(providerNames[s.provider]); }
      if (s.model) { sub.push(s.model); }
      if (s.autoApprove) { sub.push(pdT('免审批')); }
      if (s.muted) { sub.push(pdT('已关闭提醒')); }
    } else if (s.kind === 'assistant' && computerId && host) {
      sub.push(host.host.name);
    } else if (s.kind === 'assistant') {
      var phones = host ? host.devices.filter(function (d) { return d.online && !d.revoked && (d.platform === 'ios' || d.platform === 'android' || d.platform === 'web'); }) : [];
      sub.push(phones.length ? pdT('手机在线') : pdT('手机不在线，消息会在手机上线后送达'));
    } else if (s.kind === 'ai') {
      if (s.state === 'running') { sub.push(pdT('执行中')); }
      var aiCfg = host && host.config && host.config.documentAI;
      sub.push((aiCfg && aiCfg.model) ? aiCfg.model : pdT('未配置 AI'));
    }
    var paneOpen = reviewState.open && reviewState.sid === s.id;
    var activeMode = paneOpen ? reviewState.paneMode : '';
    el.innerHTML = phoneBackHtml(route().transfer ? 'discover' : 'chat') + '<div class="pd-head-main"><div class="pd-head-title">' + esc(title(s)) + '</div>' + (sub.length ? '<div class="pd-head-sub">' + esc(sub.join(' · ')) + '</div>' : '') + '</div>' +
      '<div class="pd-head-acts">' +
      (isAgent(s) ? '<button class="pd-icon-btn' + (activeMode === 'inspector' ? ' active' : '') + '" data-act="open-inspector" title="' + esc(pdT('会话检查器')) + '" aria-label="' + esc(pdT('会话检查器')) + '">' + icon('panel-right', 18) + '</button>' +
      '<button class="pd-icon-btn' + (activeMode === 'diff' ? ' active' : '') + '" data-act="open-diff" title="' + esc(pdT('代码审查')) + '" aria-label="' + esc(pdT('代码审查')) + '">' + icon('git-compare', 18) + '</button>' : '') +
      (s.kind !== 'terminal' ? '<button class="pd-icon-btn' + (activeMode === 'preview' ? ' active' : '') + '" data-act="open-browser" title="' + esc(pdT('网页渲染浏览器')) + '" aria-label="' + esc(pdT('网页渲染浏览器')) + '">' + icon('globe', 18) + '</button>' : '') +
      (isAgent(s) ? pdH('<button class="pd-icon-btn" data-act="head-model" title="模型与供应商" aria-label="模型与供应商">') + icon('cpu', 18) + '</button>' +
      '<button class="pd-icon-btn" data-act="head-skills" title="Skills" aria-label="Skills">' + icon('sparkles', 18) + '</button>' +
      '<button class="pd-icon-btn" data-act="head-mute" title="' + (s.muted ? pdT('打开提醒') : pdT('关闭提醒')) + '" aria-label="' + (s.muted ? pdT('打开提醒') : pdT('关闭提醒')) + '">' + icon(s.muted ? 'bell-off' : 'bell', 18) + '</button>' : '') +
      (s.kind === 'ai' ? '<button class="pd-btn" data-go="settings/documentAI">' + icon('settings', 15) + esc(pdT('AI 配置')) + '</button>' : '') +
      PDX.presetHeadHtml(s) +
      pdH('<button class="pd-icon-btn" data-act="chat-more" title="更多" aria-label="更多">') + icon('menu', 18) + '</button></div>';
    var ib = document.getElementById('interrupt-btn');
    if (ib) { ib.hidden = !(s.state === 'running' || s.state === 'awaiting'); }
  }

  /** groupRenderItems：把连续多个思考/工具步骤归并为执行过程组（参照 t3code / paseo 时间线折叠） */
  function groupRenderItems(items, sessState) {
    var out = [], buf = [];
    function flushBuf() {
      if (!buf.length) { return; }
      if (buf.length >= 2) {
        var active = buf.some(function (x) { return !x.done; });
        var hasErr = buf.some(function (x) { return !!x.error; });
        out.push({ t: 'workgroup', seq: buf[0].seq, at: buf[0].at, steps: buf.slice(), active: active, error: hasErr });
      } else {
        out.push(buf[0]);
      }
      buf = [];
    }
    items.forEach(function (it) {
      if (it.t === 'think' || it.t === 'tool') {
        buf.push(it);
      } else {
        flushBuf();
        out.push(it);
      }
    });
    flushBuf();
    return out;
  }

  /** renderMsgs：重绘消息；保留已展开步骤状态，原本在底部或首次打开时滚到底部 */
  function renderMsgs(first) {
    var el = document.getElementById('msgs');
    var sid = route().sid, lg = logs[sid];
    if (!el || !lg || !lg.loaded) { return; }
    Array.prototype.forEach.call(el.querySelectorAll('details[data-open-key]'), function (d) {
      openMsgKeys[d.dataset.openKey] = d.open;
    });
    var bottom = first || el.scrollHeight - el.scrollTop - el.clientHeight < 48;
    var anchor = !bottom ? captureScrollAnchor(el) : null;
    var s = session(sid);
    var items = buildItems(lg.events.length ? lg.events : [{ session: sid }], s ? s.state : '');
    var grouped = groupRenderItems(items, s ? s.state : '');
    var out = '', lastAt = 0;
    grouped.forEach(function (it) {
      if (it.at && it.at - lastAt > 5 * 60 * 1000) { out += '<div class="pd-msg-time">' + chatTime(it.at) + '</div>'; }
      if (it.at) { lastAt = it.at; }
      out += itemHtml(it, s);
    });
    if (s && s.state === 'running') {
      var hasActive = false, sawProgress = false;
      for (var wi = items.length - 1; wi >= 0; wi--) {
        var curIt = items[wi];
        if (curIt.t === 'user') { break; }
        if (curIt.t === 'agent' && curIt.streaming) { hasActive = true; break; }
        if (curIt.t === 'think' && !curIt.done) { hasActive = true; break; }
        if (curIt.t === 'tool' && !curIt.done) { hasActive = true; break; }
        if (curIt.t === 'approval' && !curIt.status) { hasActive = true; break; }
        if (curIt.t === 'think' || curIt.t === 'tool' || curIt.t === 'agent') { sawProgress = true; }
      }
      if (!hasActive) {
        out += '<div class="pd-msg pd-waiting-row">' + avatarHtml(s.kind, s) +
          '<div class="pd-msg-body"><div class="pd-bubble pd-waiting-bubble">' +
          '<span class="pd-typing" aria-hidden="true"><i></i><i></i><i></i></span>' +
          '<span class="pd-waiting-text">' + esc(sawProgress ? pdT('正在继续处理…') : pdT('正在等待响应…')) + '</span>' +
          '</div></div></div>';
      }
    }
    if (lg.events.length && !lg.noMoreBefore) {
      out = '<div class="pd-load-earlier-wrap"><button type="button" class="pd-load-earlier" data-act="load-earlier"' + (lg.loadingEarlier ? ' disabled' : '') + '>' +
        esc(lg.loadingEarlier ? pdT('正在加载…') : pdT('上滑加载更早的消息')) + '</button></div>' + out;
    }
    el.innerHTML = out || '<div class="pd-empty">' + (s && s.kind === 'assistant' ? pdT('发一条消息或拖入文件，手机上的文件传输助手马上就能收到') : (s && s.kind === 'ai' ? pdT('发送消息，开始纯净的多轮 AI 对话') : pdT('还没有消息'))) + '</div>';
    if (bottom) { el.scrollTop = el.scrollHeight; } else if (anchor) { restoreScrollAnchor(el, anchor); }
    // 首屏撑不满时自动补几页，避免“上滑”根本没有滚动条
    if (!lg.noMoreBefore && !lg.loadingEarlier && el.scrollHeight <= el.clientHeight + 80 && (lg.fillTries || 0) < 6) {
      lg.fillTries = (lg.fillTries || 0) + 1;
      loadEarlierLog(sid);
    }
    Array.prototype.forEach.call(el.querySelectorAll('img'), function (img) {
      if (!img.complete) {
        img.addEventListener('load', function () {
          if (bottom) { el.scrollTop = el.scrollHeight; }
          else if (anchor && img.getBoundingClientRect().top < el.getBoundingClientRect().top) { restoreScrollAnchor(el, anchor); }
        }, { once: true });
      }
    });
    mermaidScan();
    if (unread[sid] && document.visibilityState === 'visible') { setUnread(sid, 0); renderList(); renderRail(); }
    syncChatHistoryRail(sid);
  }

  /** chatTurnList：把会话记录归并成「用户提问 + 回复」的轮次列表，用于 AI 历史悬浮导航 */
  function chatTurnList(sid) {
    var lg = logs[sid];
    if (!lg || !lg.loaded) { return []; }
    var s = session(sid);
    var items = buildItems(lg.events.length ? lg.events : [{ session: sid }], s ? s.state : '');
    var turns = [], cur = null;
    items.forEach(function (it) {
      if (it.t === 'user' || it.t === 'host') {
        if (it.t === 'user' && (it.queued || it.cancelled)) { return; }
        if (!it.text) { return; }
        cur = { seq: it.seq, q: it.text || '', a: '', at: it.at || 0, first: true };
        turns.push(cur);
      } else if (it.t === 'agent' && cur) {
        if (it.text) { cur.a += (cur.a ? ' ' : '') + String(it.text).replace(/\s+/g, ' '); }
      }
    });
    return turns;
  }

  /** syncChatHistoryRail：消息页左侧悬浮的 AI 历史圆点导轨，鼠标悬浮展开，点圆点跳到对应问答 */
  function syncChatHistoryRail(sid) {
    var main = document.getElementById('main');
    var msgs = document.getElementById('msgs');
    var dock = document.getElementById('chat-hist-dock');
    if (!main || !msgs || !route().sid || route().file) { if (dock) { dock.remove(); } return; }
    var turns = chatTurnList(sid);
    if (!turns.length) { if (dock) { dock.remove(); } return; }
    if (!dock) {
      dock = document.createElement('div');
      dock.id = 'chat-hist-dock';
      dock.className = 'pd-hist-dock pd-hist-chat';
      main.appendChild(dock);
    }
    var sig = turns.map(function (t) { return t.seq + ':' + t.q.length + ':' + t.a.length; }).join('|') + ':' + sid;
    if (dock.dataset.sig === sig) { return; }
    dock.dataset.sig = sig;
    dock.innerHTML = '<div class="pd-hist-handle" title="' + esc(pdT('AI 历史')) + '" aria-label="' + esc(pdT('AI 历史')) + '">' + icon('history', 14) + '</div>' +
      '<div class="pd-hist-rail">' + turns.map(function (t, i) {
        return '<button type="button" class="pd-hist-dot" data-hist-seq="' + t.seq + '" aria-label="' + esc(pdT('AI 历史') + ' ' + (i + 1)) + '">' +
          '<span class="pd-hist-dot-core"></span>' +
          '<span class="pd-hist-card" role="tooltip">' +
          '<span class="pd-hist-card-q">' + esc(String(t.q).slice(0, 180)) + '</span>' +
          (t.a ? '<span class="pd-hist-card-a">' + esc(String(t.a).slice(0, 180)) + '</span>' : '') +
          '<span class="pd-hist-card-meta"><span>' + (i + 1) + pdT(' / ') + turns.length + '</span>' + (t.at ? '<span>' + esc(chatTime(t.at)) + '</span>' : '') + '</span>' +
          '</span></button>';
      }).join('') + '</div>';
  }

  function stepRowHtml(it) {
    var key = it.streamKey || (it.t + ':' + it.seq);
    var savedOpen = openMsgKeys[key];
    var isOpen = typeof savedOpen === 'boolean' ? savedOpen : (!it.done || !!it.error);
    if (it.t === 'think') {
      return '<div class="pd-tl-step' + (!it.done ? ' running' : '') + '" data-stream-key="' + esc(key) + '">' +
        '<span class="pd-tl-dot"></span>' +
        '<details class="pd-think pd-tl-card" data-open-key="' + esc(key) + '"' + (isOpen ? ' open' : '') + '>' +
        '<summary>' + icon('brain', 14) + '<span>' + (it.done ? pdT('思考过程') : pdT('正在思考…')) + '</span>' + (!it.done ? '<span class="pd-step-live">' + icon('loader', 12) + '</span>' : '') + '</summary>' +
        '<pre>' + esc(it.text || '') + '</pre></details></div>';
    }
    var input = it.input && typeof it.input.command === 'string' && Object.keys(it.input).length <= 2 ? it.input.command : JSON.stringify(it.input, null, 2);
    var kindLabel = { command: pdT('命令'), exec: pdT('命令'), bash: pdT('命令'), shell: pdT('命令'), read: pdT('读取'), write: pdT('写入'), edit: pdT('编辑'), search: pdT('搜索'), grep: pdT('搜索'), glob: pdT('搜索'), web: pdT('网页'), fetch: pdT('网页') }[it.kind] || '';
    return '<div class="pd-tl-step' + (!it.done ? ' running' : (it.error ? ' err' : '')) + '" data-stream-key="' + esc(key) + '">' +
      '<span class="pd-tl-dot"></span>' +
      '<details class="pd-tool pd-tl-card' + (it.error ? ' err' : '') + '" data-open-key="' + esc(key) + '"' + (isOpen ? ' open' : '') + '>' +
      '<summary>' + icon(toolIcon(it.kind), 14) + (kindLabel ? '<span class="pd-tool-tag">' + esc(kindLabel) + '</span>' : '') +
      '<span class="pd-tool-sum">' + esc(it.summary) + '</span>' +
      (!it.done ? icon('loader', 14) : (it.error ? icon('circle-x', 14) : icon('check', 13))) + '</summary>' +
      (input && input !== '{}' ? '<pre class="pd-tool-in">' + esc(input) + '</pre>' : '') +
      (it.output ? '<pre class="pd-tool-out">' + esc(pdT(it.output)) + '</pre>' : '') + '</details></div>';
  }

  /** itemHtml：一条消息；「我」在右侧，Agent 与手机在左侧 */
  function itemHtml(it, s) {
    var mine, body, who, extraAttr = '';
    var agentKind = s ? s.kind : '';
    switch (it.t) {
      case 'user':
        mine = !it.phone;
        var textStr = it.text || '';
        var isLong = textStr.length > 320 || textStr.split('\n').length > 6;
        var uKey = 'u:' + it.seq;
        var uExpanded = !!openMsgKeys[uKey];
        var qMeta = it.cancelled
          ? pdH('<div class="pd-queued pd-cancelled">已撤销排队</div>')
          : (it.queued
              ? '<div class="pd-queued-row"><span class="pd-queued">' + esc(pdT('排队中，Agent 空闲后发送')) + '</span>' +
                (it.clientId
                  ? '<button class="pd-queued-btn pd-queued-force" data-act="q-force" data-cid="' + esc(it.clientId) + '">' + esc(pdT('强制提交')) + '</button>' +
                    '<button class="pd-queued-btn" data-act="q-edit" data-cid="' + esc(it.clientId) + '" data-text="' + esc(textStr) + '">' + esc(pdT('编辑')) + '</button>' +
                    '<button class="pd-queued-btn danger" data-act="q-cancel" data-cid="' + esc(it.clientId) + '">' + esc(pdT('撤销')) + '</button>'
                  : '') +
                '</div>'
              : '');
        var isAsst = s && s.kind === 'assistant';
        body = '<div class="pd-bubble ' + (isAsst ? 'pd-md' : 'plain') + (isLong ? ' pd-user-long' : '') + (it.cancelled ? ' pd-msg-cancelled' : '') + '">' +
          '<div class="pd-user-txt' + (isLong && !uExpanded ? ' clamped' : '') + '">' + (isAsst ? md(textStr) : esc(textStr)) + '</div>' +
          (isLong ? '<button type="button" class="pd-link pd-user-more" data-act="toggle-user-msg" data-key="' + esc(uKey) + '">' + esc(uExpanded ? pdT('收起') : pdT('展开全部')) + '</button>' : '') +
          '</div>' +
          (it.attachments.length ? '<div class="pd-attach">' + it.attachments.map(function (a) { return '<span>' + esc(a.split('/').pop()) + '</span>'; }).join('') + '</div>' : '') +
          (it.skills && it.skills.length ? '<div class="pd-attach">' + it.skills.map(function (k) { return '<span>' + icon('sparkles', 12) + esc(k) + '</span>'; }).join('') + '</div>' : '') +
          qMeta +
          (textStr && !it.queued && !it.cancelled
            ? '<div class="pd-msg-acts pd-msg-acts-user">' +
              '<button type="button" class="pd-msg-act" data-act="msg-copy" data-seq="' + it.seq + '" title="' + esc(pdT('复制')) + '" aria-label="' + esc(pdT('复制')) + '">' + icon('copy', 13) + '<span>' + esc(pdT('复制')) + '</span></button>' +
              '<button type="button" class="pd-msg-act pd-msg-act-del" data-act="msg-del" data-seq="' + it.seq + '" title="' + esc(pdT('删除')) + '" aria-label="' + esc(pdT('删除')) + '">' + icon('trash', 13) + '<span>' + esc(pdT('删除')) + '</span></button>' +
              '</div>'
            : '');
        who = mine ? 'host' : 'phone';
        break;
      case 'host':
        mine = true; who = 'host';
        body = (s && s.kind === 'assistant' ? ('<div class="pd-bubble pd-md">' + md(it.text) + '</div>') : ('<div class="pd-bubble plain">' + esc(it.text) + '</div>')) +
          (it.text
            ? '<div class="pd-msg-acts pd-msg-acts-user">' +
              '<button type="button" class="pd-msg-act" data-act="msg-copy" data-seq="' + it.seq + '" title="' + esc(pdT('复制')) + '" aria-label="' + esc(pdT('复制')) + '">' + icon('copy', 13) + '<span>' + esc(pdT('复制')) + '</span></button>' +
              '<button type="button" class="pd-msg-act pd-msg-act-del" data-act="msg-del" data-seq="' + it.seq + '" title="' + esc(pdT('删除')) + '" aria-label="' + esc(pdT('删除')) + '">' + icon('trash', 13) + '<span>' + esc(pdT('删除')) + '</span></button>' +
              '</div>'
            : '');
        break;
      case 'agent':
        mine = false; who = agentKind;
        if (it.streamKey) { extraAttr = ' data-stream-key="' + esc(it.streamKey) + '"'; }
        var msgCtx = s && s.workspaceId ? { ws: s.workspaceId, dir: s.cwd && s.cwd !== '.' ? s.cwd : '' } : null;
        var msgKey = it.streamKey || ('seq:' + it.seq);
        var isRaw = !!rawMsgKeys[msgKey];
        body = '<div class="pd-bubble ' + (isRaw ? 'plain' : 'pd-md') + '">' +
          (it.text
            ? ((isRaw ? esc(it.text) : md(it.text, msgCtx)) + (it.streaming ? ' <span class="pd-stream-cursor">▍</span>' : ''))
            : (it.streaming ? '<span class="pd-typing" aria-hidden="true"><i></i><i></i><i></i></span>' : '')) +
          '</div>' +
          (!it.streaming && it.text
            ? '<div class="pd-msg-acts">' +
              '<button type="button" class="pd-msg-act" data-act="msg-copy" data-seq="' + it.seq + '" data-mkey="' + esc(msgKey) + '" title="' + esc(pdT('复制')) + '" aria-label="' + esc(pdT('复制')) + '">' + icon('copy', 13) + '<span>' + esc(pdT('复制')) + '</span></button>' +
              '<button type="button" class="pd-msg-act' + (isRaw ? ' active' : '') + '" data-act="msg-raw" data-seq="' + it.seq + '" data-mkey="' + esc(msgKey) + '" title="' + esc(pdT(isRaw ? 'Markdown 渲染' : '显示原文')) + '" aria-label="' + esc(pdT(isRaw ? 'Markdown 渲染' : '显示原文')) + '">' + icon(isRaw ? 'eye' : 'code', 13) + '</button>' +
              '<button type="button" class="pd-msg-act pd-msg-act-del" data-act="msg-del" data-seq="' + it.seq + '" title="' + esc(pdT('删除')) + '" aria-label="' + esc(pdT('删除')) + '">' + icon('trash', 13) + '<span>' + esc(pdT('删除')) + '</span></button>' +
              '</div>'
            : '');
        break;
      case 'workgroup':
        var wgKey = 'wg:' + it.seq;
        var wgSaved = openMsgKeys[wgKey];
        var wgOpen = typeof wgSaved === 'boolean' ? wgSaved : (it.active || it.error);
        var thinkCnt = it.steps.filter(function (x) { return x.t === 'think'; }).length;
        var toolCnt = it.steps.length - thinkCnt;
        var wgParts = [];
        if (thinkCnt) { wgParts.push(pdT('思考 ') + thinkCnt); }
        if (toolCnt) { wgParts.push(pdT('工具 ') + toolCnt); }
        var wgActiveStep = it.steps.filter(function (x) { return !x.done; }).slice(-1)[0];
        var wgSummary = it.active
          ? (pdT('正在执行 · ') + (wgActiveStep && wgActiveStep.summary ? wgActiveStep.summary : pdT('第 ') + it.steps.length + pdT(' 步')))
          : (it.error ? pdT('执行步骤中出现异常（共 ') + it.steps.length + pdT(' 步）') : pdT('已完成 ') + it.steps.length + pdT(' 个执行步骤（') + wgParts.join(' · ') + '）');
        return '<div class="pd-msg" data-seq="' + it.seq + '"><div style="width:var(--pd-chat-avatar)"></div><div class="pd-msg-body">' +
          '<details class="pd-work-group' + (it.active ? ' active' : (it.error ? ' err' : '')) + '" data-open-key="' + esc(wgKey) + '"' + (wgOpen ? ' open' : '') + '>' +
          '<summary>' + (it.active ? icon('loader', 14) : (it.error ? icon('alert-circle', 14) : icon('list-checks', 14))) +
          '<span class="pd-work-title">' + esc(wgSummary) + '</span>' + icon('chevron-down', 14) + '</summary>' +
          '<div class="pd-work-timeline">' + it.steps.map(stepRowHtml).join('') + '</div></details></div></div>';
      case 'think':
      case 'tool':
        return '<div class="pd-msg" data-seq="' + it.seq + '"><div style="width:var(--pd-chat-avatar)"></div><div class="pd-msg-body"><div class="pd-work-timeline pd-work-single">' + stepRowHtml(it) + '</div></div></div>';
      case 'approval':
        mine = false; who = agentKind;
        var detail = it.input && typeof it.input.command === 'string' ? it.input.command : (it.summary || JSON.stringify(it.input, null, 2));
        body = '<div class="pd-approval"><div class="pd-approval-title">' + icon('shield-alert', 16) + approvalTitle(it.kind) + '<span class="pd-muted" style="margin-left:auto;font-weight:400">' + esc(it.tool) + '</span></div>' +
          '<pre>' + esc(detail) + '</pre>' + (it.status ? '<div class="pd-approval-done">' + approvalStatus(it.status) + '</div>' :
          '<div class="pd-approval-acts"><button class="pd-btn pd-btn-primary" data-act="decide" data-id="' + esc(it.id) + pdH('" data-action="allow">允许</button>') +
          '<button class="pd-btn" data-act="decide" data-id="' + esc(it.id) + pdH('" data-action="deny">拒绝</button>') +
          '<button class="pd-link" data-act="decide" data-id="' + esc(it.id) + pdH('" data-action="always">本会话总是允许此类操作</button></div>')) + '</div>';
        break;
      case 'diff':
        mine = false; who = agentKind;
        body = '<div class="pd-card-msg"><div style="display:flex;align-items:center;gap:6px;margin-bottom:6px">' + icon('git-compare', 16) + pdT('改动了 ') + it.files.length + pdH(' 个文件</div>') +
          it.files.map(function (f) {
            var gone = f.status === 'deleted' || f.status === 'D';
            var isHtml = /\.(html?|svg)$/i.test(f.path || '');
            var name = !gone && (f.ref || f.path)
              ? '<button class="pd-link" data-act="diff-ref" data-ref="' + esc(f.ref || '') + '" data-path="' + esc(f.path || '') + pdH('" title="审查改动">') + esc(f.path) + '</button>'
              : (f.abs && !gone ? '<button class="pd-link" data-act="diff-open" data-abs="' + esc(f.abs) + '">' + esc(f.path) + '</button>' : '<span>' + esc(f.path) + '</span>');
            var htmlPreviewBtn = isHtml && !gone
              ? '<button class="pd-icon-btn" data-act="diff-html" data-ref="' + esc(f.ref || '') + '" data-path="' + esc(f.path || '') + '" title="' + esc(pdT('实时渲染 HTML')) + '" aria-label="' + esc(pdT('实时渲染 HTML')) + '">' + icon('eye', 14) + '</button>'
              : '';
            var reveal = htmlPreviewBtn +
              (f.abs && !gone ? '<button class="pd-icon-btn" data-act="diff-open" data-abs="' + esc(f.abs) + pdH('" title="打开文件" aria-label="打开文件">') + icon('file-text', 14) + '</button>' : '') +
              (f.abs ? '<button class="pd-icon-btn" data-act="diff-reveal" data-abs="' + esc(f.abs) + '" data-gone="' + (gone ? 1 : 0) + pdH('" title="显示所在文件夹" aria-label="显示所在文件夹">') + icon('folder-open', 14) + '</button>' : '');
            var stat = f.binary ? '<span class="pd-muted">' + (f.status === 'added' || f.status === 'A' ? pdT('新建') : gone ? pdT('删除') : pdT('已修改')) + pdH(' · 二进制</span>') :
              '<span class="pd-add">+' + (f.added || 0) + '</span><span class="pd-del">-' + (f.removed || 0) + '</span>';
            return '<div class="pd-diff-row">' + name + stat + reveal + '</div>';
          }).join('') + '</div>';
        break;
      case 'sys':
        return '<div class="pd-sys' + (it.error ? ' err' : '') + '" data-seq="' + it.seq + '">' + esc(PdI18n.error(it.text)) + (it.retryable ? pdH(' <button class="pd-link" data-act="retry">重试</button>') : '') + '</div>';
      case 'relay':
      case 'file':
        mine = !it.up; who = mine ? 'host' : 'phone';
        body = fileHtml(it);
        break;
      default:
        return '';
    }
    return '<div class="pd-msg' + (mine ? ' mine' : '') + '" data-seq="' + it.seq + '"' + extraAttr + '>' + avatarHtml(who, true) + '<div class="pd-msg-body">' + body + '</div></div>';
  }

  function toolIcon(kind) {
    return { command: 'terminal', exec: 'terminal', bash: 'terminal', shell: 'terminal', read: 'file-text', write: 'pencil', edit: 'pencil', search: 'search', grep: 'search', glob: 'search', web: 'external-link', fetch: 'external-link', task: 'bot', agent: 'bot' }[kind] || 'wrench';
  }
  function approvalTitle(kind) {
    return { command: pdT('要执行命令'), exec: pdT('要执行命令'), edit: pdT('要修改文件'), write: pdT('要写入文件'), read: pdT('要读取文件'), web: pdT('要访问网络'), fetch: pdT('要访问网络') }[kind] || pdT('需要你确认');
  }
  function approvalStatus(st) {
    return { allowed: pdT('已允许'), allow: pdT('已允许'), always: pdT('已允许（本会话总是允许）'), denied: pdT('已拒绝'), deny: pdT('已拒绝'), expired: pdT('已过期'), canceled: pdT('已取消') }[st] || pdT('已处理');
  }

  /** fileHtml：文件消息；图片直接显示，其他文件显示卡片 */
  function fileHtml(it) {
    var src = assistantFileURL(it.seq);
    if (isImage(it.name)) {
      return '<button class="pd-img" data-act="preview" data-seq="' + it.seq + '" data-name="' + esc(it.name) + '"><img alt="' + esc(it.name) + '" src="' + src + '" loading="lazy"></button>';
    }
    var ext = (/\.(\w+)$/.exec(it.name || '') || ['', 'FILE'])[1].toUpperCase().slice(0, 4);
    var color = { PDF: '#F4524D', DOC: '#2B7BF0', DOCX: '#2B7BF0', XLS: '#1FA463', XLSX: '#1FA463', PPT: '#F07A2B', PPTX: '#F07A2B', ZIP: '#9B6DE0', MD: '#5A6475', TXT: '#5A6475' }[ext] || '#8A94A6';
    return '<div class="pd-file"><div class="pd-file-main"><div style="flex:1;min-width:0"><div class="pd-file-name">' + esc(it.name) + '</div><div class="pd-file-size">' + fmtSize(it.size) + '</div></div>' +
      '<div class="pd-file-ext" style="background:' + color + '">' + esc(ext) + '</div></div>' +
      '<div class="pd-file-foot"><button class="pd-link" data-act="file-open" data-seq="' + it.seq + pdH('">打开</button><button class="pd-link" data-act="file-reveal" data-seq="') + it.seq + pdH('">显示</button></div></div>');
  }

  function assistantFileURL(seq) {
    return (computerId ? P + '/api/assistant/file' : '/admin/api/assistant/file') + '?seq=' + encodeURIComponent(seq);
  }

  function renderPending() {
    var el = document.getElementById('pending');
    if (!el) { return; }
    el.innerHTML = pending.map(function (p, i) {
      return '<span>' + esc(p.name) + '<button class="pd-icon-btn" style="width:18px;height:18px" data-act="unpend" data-i="' + i + pdH('" aria-label="移除">') + icon('x', 12) + '</button></span>';
    }).join('');
    syncSend();
  }

  function syncSend() {
    var input = document.getElementById('input'), btn = document.getElementById('send');
    if (input && btn) { btn.disabled = !input.value.trim() && !pending.length; }
  }

  /**
   * send：发送当前输入
   *
   * 文件传输助手：文字以「电脑」身份发给手机；Agent 会话：与手机相同的发消息接口，附件路径随消息一起发送。
   */
  function send() {
    var s = session(route().sid);
    var input = document.getElementById('input');
    if (!s || !input) { return; }
    var text = input.value;
    if (!text.trim() && !pending.length) { return; }
    promptHistory = { sid: '', items: [], index: 0, draft: '' };
    renderPromptHistory();
    promptHistory = { sid: '', items: [], index: 0, draft: '' };
    // 指令在电脑端执行（/compact 交给 Agent）
    var cmd = isAgent(s) && !pending.length ? /^\/(\S+)(?:\s|$)/.exec(text.trim()) : null;
    if (cmd && cmd[1] !== 'compact' && CMDS.some(function (c) { return c[0] === '/' + cmd[1].toLowerCase(); })) {
      promptHistory = { sid: '', items: [], index: 0, draft: '' };
      input.value = '';
      saveDraft(s.id, '');
      syncSend();
      autoGrow(input);
      renderCmds();
      runCmd('/' + cmd[1].toLowerCase());
      return;
    }
    input.value = '';
    saveDraft(s.id, '');
    syncSend();
    autoGrow(input);
    var p;
    if (s.kind === 'assistant') {
      p = api('POST', computerId ? P + '/api/assistant/messages' : '/admin/api/assistant/text', { text: text });
    } else if (s.kind === 'ai') {
      p = api('POST', P + '/api/sessions/' + encodeURIComponent(s.id) + '/messages', { text: text, clientId: 'desk-' + Date.now() + '-' + Math.random().toString(36).slice(2, 8) });
    } else {
      var att = pending.map(function (x) { return x.path; });
      var skills = chosenSkills[s.id] || [];
      pending = [];
      delete chosenSkills[s.id];
      renderPending();
      renderChosen();
      renderCmds();
      p = api('POST', P + '/api/sessions/' + encodeURIComponent(s.id) + '/messages', { text: text, attachments: att, skills: skills, clientId: 'desk-' + Date.now() + '-' + Math.random().toString(36).slice(2, 8) });
    }
    p.catch(function (e) { input.value = text; syncSend(); autoGrow(input); if (skills && skills.length) { chosenSkills[s.id] = skills; renderChosen(); } toast(e.message); });
  }

  function saveDraft(id, text) {
    var d = load('pd.draft', {});
    if (text) { d[id] = text; } else { delete d[id]; }
    save('pd.draft', d);
  }

  /** confirmSend：文件传输助手发送前先让用户确认 */
  var sendQueue = [];
  function confirmSend(files) {
    sendQueue = files;
    modal(computerId ? pdT('发送文件') + ' · ' + host.host.name : pdT('发送给手机'), pdH('<div class="pd-muted" style="font-size:0.75rem;margin-bottom:8px">共 ') + files.length + pdH(' 个文件</div><div class="pd-pick-list">') + files.map(function (f) {
      return '<div class="pd-pick-row" style="cursor:default">' + icon(isImage(f.name) ? 'image' : 'file', 16) + '<span style="flex:1;min-width:0;overflow:hidden;text-overflow:ellipsis;white-space:nowrap">' + esc(f.name) + '</span><span class="pd-muted" style="font-size:0.75rem">' + fmtSize(f.size) + '</span></div>';
    }).join('') + '</div>', pdH('<button class="pd-btn" data-act="modal-close">取消</button><button class="pd-btn pd-btn-primary" data-act="send-files-ok">发送</button>'));
  }

  /** sendFiles：文件传输助手确认后发给手机；Agent 会话先作为附件，随下一条消息发送 */
  function sendFiles(files) {
    var s = session(route().sid);
    if (!s || !files.length) { return; }
    if (s.kind === 'assistant') { confirmSend(files); return; }
    uploadForm(P + '/api/sessions/' + encodeURIComponent(s.id) + '/attach', files).then(function (r) {
      if (route().sid !== s.id) { return; }
      (r.paths || []).forEach(function (p) { pending.push({ name: p.split('/').pop(), path: p }); });
      renderPending();
      var input = document.getElementById('input');
      if (input) { input.focus(); }
    }).catch(function (e) { toast(e.message); });
  }

  /** pastedFiles：剪贴板里的文件；截图等没有名字的图片按时间命名 */
  function pastedFiles(e) {
    var out = [];
    var items = (e.clipboardData && e.clipboardData.items) || [];
    Array.prototype.forEach.call(items, function (it) {
      if (it.kind !== 'file') { return; }
      var f = it.getAsFile();
      if (!f) { return; }
      if (!f.name || /^image\.\w+$/.test(f.name)) {
        var d = new Date();
        var ext = (f.type.split('/')[1] || 'png').replace('jpeg', 'jpg');
        f = new File([f], pdT('粘贴图片-') + d.getFullYear() + pad(d.getMonth() + 1) + pad(d.getDate()) + '-' + pad(d.getHours()) + pad(d.getMinutes()) + pad(d.getSeconds()) + '.' + ext, { type: f.type });
      }
      out.push(f);
    });
    return out;
  }

  /** chatText：会话的全部文字（复制全部对话） */
  function chatText(sid) {
    var lg = logs[sid];
    if (!lg) { return ''; }
    return buildItems(lg.events).map(function (it) {
      switch (it.t) {
        case 'user': return (it.phone ? pdT('手机：') : pdT('我：')) + it.text;
        case 'host': return pdT('电脑：') + it.text;
        case 'agent': return it.text;
        case 'tool': return '[' + it.summary + ']' + (it.output ? '\n' + it.output : '');
        case 'sys': return PdI18n.error(it.text);
        case 'file': return pdT('[文件] ') + it.name;
        default: return '';
      }
    }).filter(Boolean).join('\n\n');
  }

  /** itemText：一条消息的文字 */
  function itemText(sid, seq) {
    var lg = logs[sid];
    var it = lg && buildItems(lg.events).filter(function (x) { return x.seq === seq; })[0];
    if (!it) { return ''; }
    return it.text || it.output || it.name || '';
  }

  /* ---------- 斜杠指令、模型与供应商、skill、接着电脑上的会话 ---------- */
  var CMDS = [
    ['/model', pdT('切换模型'), 'cpu'],
    ['/provider', pdT('切换模型供应商'), 'server'],
    ['/skills', pdT('查看、启用并选用 skill'), 'sparkles'],
    ['/resume', pdT('接着电脑上的会话聊'), 'history'],
    ['/new', pdT('在同一 Agent 和目录下开新会话'), 'plus'],
    ['/stop', pdT('打断当前执行'), 'square'],
    ['/status', pdT('查看当前会话状态'), 'info'],
    ['/usage', pdT('查看本会话用量'), 'layout-grid'],
    ['/compact', pdT('压缩上下文'), 'layout-grid']
  ];
  var cmdIndex = 0;
  var chosenSkills = {};          // 会话 ID → 下一条消息要用的 skill [{ name, path }]

  /** matchCmds：输入以 / 开头且还没有空格时匹配指令 */
  function matchCmds(text) {
    if (!/^\/\S*$/.test(text || '')) { return []; }
    return CMDS.filter(function (c) { return c[0].indexOf(text.toLowerCase()) === 0; });
  }

  /** renderCmds：输入框上方的指令候选 */
  function renderCmds() {
    var box = document.getElementById('cmds'), input = document.getElementById('input');
    var s = session(route().sid);
    if (!box || !input) { return; }
    var list = s && isAgent(s) ? matchCmds(input.value) : [];
    if (!list.length) { box.innerHTML = ''; box.hidden = true; return; }
    cmdIndex = Math.min(cmdIndex, list.length - 1);
    box.hidden = false;
    box.innerHTML = list.map(function (c, i) {
      return '<button class="pd-cmd' + (i === cmdIndex ? ' active' : '') + '" data-act="cmd" data-cmd="' + c[0] + '">' + icon(c[2], 16) + '<span class="pd-mono">' + c[0] + '</span><span class="pd-muted">' + c[1] + '</span></button>';
    }).join('');
  }

  /** pickCmd：选中指令；/compact 交给 Agent，其余在这里执行 */
  function pickCmd(name) {
    var input = document.getElementById('input');
    if (!input) { return; }
    if (name === '/compact') { input.value = '/compact'; renderCmds(); send(); return; }
    input.value = '';
    saveDraft(route().sid, '');
    syncSend();
    renderCmds();
    runCmd(name);
  }

  /** runCmd：执行指令 */
  function runCmd(name) {
    var s = session(route().sid);
    if (!s) { return; }
    switch (name) {
      case '/model': chooseModel(s); break;
      case '/provider': chooseProvider(s); break;
      case '/skills': skillsModal(s); break;
      case '/status': statusModal(s); break;
      case '/usage': usageModal(s); break;
      case '/resume': externalModal(); break;
      case '/stop':
        api('POST', P + '/api/sessions/' + encodeURIComponent(s.id) + '/interrupt').then(function () { toast(pdT('已打断')); }).catch(function (er) { toast(er.message); });
        break;
      case '/new':
        api('POST', P + '/api/sessions', { kind: s.kind, workspaceId: s.workspaceId, cwd: s.cwd, model: s.model }).then(function (s2) {
          if (s.provider) { return api('PATCH', P + '/api/sessions/' + encodeURIComponent(s2.id), { provider: s.provider }); }
          return s2;
        }).then(function (s2) {
          sessions.push(s2);
          location.hash = 'chat/' + encodeURIComponent(s2.id);
        }).catch(function (er) { toast(er.message); });
        break;
    }
  }

  /** infoRows：弹窗里的「名称 内容」列表 */
  function infoRows(rows) {
    return '<dl class="pd-kv">' + rows.map(function (r) { return '<dt>' + esc(r[0]) + '</dt><dd>' + esc(r[1]) + '</dd>'; }).join('') + '</dl>';
  }

  /** statusModal：当前会话状态 */
  function statusModal(s) {
    var st = { running: pdT('执行中'), awaiting: pdT('等待审批'), interrupted: pdT('已打断'), error: pdT('出错'), exited: pdT('已结束') }[s.state] || pdT('空闲');
    modal(pdT('会话状态'), infoRows([
      ['Agent', AGENT[s.kind] || s.kind],
      [pdT('模型'), s.model || pdT('默认')],
      [pdT('供应商'), s.provider || pdT('跟随电脑设置')],
      [pdT('工作目录'), s.cwd || pdT('工作区根目录')],
      [pdT('状态'), st],
      [pdT('审批'), s.autoApprove ? pdT('免审批') : pdT('需要确认')],
      [pdT('提醒'), s.muted ? pdT('已关闭') : pdT('已开启')]
    ]), pdH('<button class="pd-btn pd-btn-primary" data-act="modal-close">好</button>'));
  }

  /** usageModal：本会话累计用量（按已加载的记录统计） */
  function usageModal(s) {
    var lg = logs[s.id], turns = 0, inTok = 0, outTok = 0, cost = 0;
    ((lg && lg.events) || []).forEach(function (e) {
      if (e.type !== 'usage') { return; }
      var d = typeof e.data === 'string' ? JSON.parse(e.data) : (e.data || {});
      turns++;
      inTok += d.inputTokens || 0;
      outTok += d.outputTokens || 0;
      cost += d.costUsd || 0;
    });
    var rows = [[pdT('轮数'), String(turns)], [pdT('输入'), inTok + ' tokens'], [pdT('输出'), outTok + ' tokens']];
    if (cost > 0) { rows.push([pdT('费用'), '$' + cost.toFixed(4)]); }
    modal(pdT('本会话用量'), infoRows(rows), pdH('<button class="pd-btn pd-btn-primary" data-act="modal-close">好</button>'));
  }

  /** patchSession：修改会话并刷新界面 */
  function patchSession(s, body, done) {
    return api('PATCH', P + '/api/sessions/' + encodeURIComponent(s.id), body).then(function (s2) {
      Object.assign(s, s2);
      renderHead();
      renderList();
      if (done) { toast(done); }
      return s2;
    }).catch(function (er) { toast(er.message); });
  }

  /** chooseModel：切换模型（列表来自 Agent 或所选供应商） */
  function chooseModel(s) {
    api('GET', P + '/api/agents/' + s.kind + '/models' + (s.provider ? '?provider=' + encodeURIComponent(s.provider) : '')).then(function (list) {
      list = list || [];
      modal(pdT('切换模型'), (list.length ? '<div class="pd-pick-list">' + list.map(function (m) {
        return '<button class="pd-pick-row' + (m === s.model ? ' active' : '') + '" data-act="model-pick" data-model="' + esc(m) + '">' + icon(m === s.model ? 'check' : 'cpu', 16) + '<span class="pd-mono">' + esc(m) + '</span></button>';
      }).join('') + '</div>' : pdH('<div class="pd-muted">没有查到可选模型，可以直接填写</div>')) +
        pdH('<div class="pd-field" style="margin-top:10px"><label for="model-custom">其他模型</label><input class="pd-input pd-mono" id="model-custom" placeholder="填写模型名称" value=""></div>'),
        (s.model ? pdH('<button class="pd-btn" data-act="model-pick" data-model="">恢复默认</button>') : '') + pdH('<button class="pd-btn" data-act="modal-close">取消</button><button class="pd-btn pd-btn-primary" data-act="model-custom">使用</button>'));
    }).catch(function (er) { toast(er.message); });
  }

  /** chooseProvider：切换模型供应商（CC Switch 中的供应商，只影响这个会话） */
  function chooseProvider(s) {
    if (!isAgent(s)) { toast(pdT('当前会话类型不支持切换供应商')); return; }
    api('GET', P + '/api/agents/' + s.kind + '/providers').then(function (r) {
      if (!r.available) { toast(pdT('电脑上没有找到 CC Switch')); return; }
      var cur = (r.list || []).filter(function (p) { return p.current; })[0];
      var rows = [{ id: '', name: pdT('跟随电脑当前设置'), host: cur ? pdT('当前：') + cur.name : '' }].concat(r.list || []);
      modal(pdT('模型供应商'), pdH('<div class="pd-muted" style="font-size:0.75rem;margin-bottom:8px">只对这个会话生效，不影响电脑上的其他会话</div><div class="pd-pick-list">') + rows.map(function (p) {
        var on = (s.provider || '') === p.id;
        return '<button class="pd-pick-row' + (on ? ' active' : '') + '" data-act="provider-pick" data-id="' + esc(p.id) + '">' + icon(on ? 'check' : 'server', 16) +
          '<span style="flex:1;min-width:0"><div>' + esc(p.name) + (p.current ? pdH(' <span class="pd-muted" style="font-size:0.75rem">电脑当前</span>') : '') + '</div>' + (p.host ? '<div class="pd-path">' + esc(p.host) + '</div>' : '') + '</span></button>';
      }).join('') + '</div>', pdH('<button class="pd-btn" data-act="modal-close">关闭</button>'));
    }).catch(function (er) { toast(er.message); });
  }

  /** skillsModal：skill 列表；开关控制是否启用，勾选后随下一条消息使用，点名称查看说明 */
  var skillList = [];
  function skillsModal(s) {
    if (!isAgent(s)) { toast(pdT('这个 Agent 暂不支持 skill')); return; }
    modal('Skills', pdH('<div class="pd-muted">正在读取…</div>'), pdH('<button class="pd-btn" data-act="modal-close">完成</button>'));
    api('GET', P + '/api/agents/' + s.kind + '/skills?session=' + encodeURIComponent(s.id)).then(function (list) {
      skillList = list || [];
      renderSkills(s);
    }).catch(function (er) { closeModal(); toast(er.message); });
  }
  function renderSkills(s) {
    var chosen = chosenSkills[s.id] || [];
    var scope = { project: pdT('项目'), user: pdT('本机'), system: pdT('自带'), admin: pdT('管理员') };
    modal('Skills', skillList.length ? pdH('<div class="pd-muted" style="font-size:0.75rem;margin-bottom:8px">勾选的 skill 会随下一条消息使用；右侧开关控制是否启用</div><div class="pd-pick-list" style="max-height:420px">') + skillList.map(function (k) {
      var picked = chosen.some(function (c) { return c.path === k.path; });
      return '<div class="pd-pick-row" style="cursor:default">' +
        '<input type="checkbox" class="pd-skill-pick" data-path="' + esc(k.path) + '"' + (picked ? ' checked' : '') + (k.enabled ? '' : ' disabled') + pdH(' aria-label="随下一条消息使用">') +
        '<button class="pd-link" style="flex:1;min-width:0;text-align:left" data-act="skill-view" data-path="' + esc(k.path) + '"><div>' + esc(k.name) + ' <span class="pd-muted" style="font-size:0.75rem">' + (scope[k.scope] || k.scope) + '</span></div>' +
        '<div class="pd-path" style="white-space:nowrap;overflow:hidden;text-overflow:ellipsis">' + esc(k.description || '') + '</div></button>' +
        '<label class="pd-switch"><input type="checkbox" class="pd-skill-toggle" data-path="' + esc(k.path) + '"' + (k.enabled ? ' checked' : '') + pdH(' aria-label="启用"><span></span></label></div>');
    }).join('') + '</div>' : pdH('<div class="pd-muted">没有找到已安装的 skill</div>'), pdH('<button class="pd-btn pd-btn-primary" data-act="modal-close">完成</button>'));
  }

  /** renderChosen：输入框上方显示已选的 skill */
  function renderChosen() {
    var el = document.getElementById('chosen');
    var sid = route().sid, list = chosenSkills[sid] || [];
    if (!el) { return; }
    el.innerHTML = list.map(function (k, i) {
      return '<span>' + icon('sparkles', 12) + esc(k.name) + '<button class="pd-icon-btn" style="width:18px;height:18px" data-act="unskill" data-i="' + i + pdH('" aria-label="移除">') + icon('x', 12) + '</button></span>';
    }).join('');
  }

  /** externalModal：电脑上最近的 Claude Code 与 Codex 会话，选一个接着聊 */
  var externalList = [];
  function externalModal() {
    modal(pdT('接着电脑上的会话'), pdH('<div class="pd-muted">正在读取…</div>'), pdH('<button class="pd-btn" data-act="modal-close">取消</button>'));
    api('GET', P + '/api/external?limit=80').then(function (list) {
      externalList = list || [];
      modal(pdT('接着电脑上的会话'), externalList.length ? '<div class="pd-pick-list" style="max-height:440px">' + externalList.map(function (x, i) {
        return '<button class="pd-pick-row" data-act="external-pick" data-i="' + i + '">' + avatarHtml(x.kind, true) +
          '<span style="flex:1;min-width:0"><div style="display:flex;gap:6px;align-items:baseline"><span style="flex:1;min-width:0;white-space:nowrap;overflow:hidden;text-overflow:ellipsis">' + esc(x.title) + '</span>' + (x.session ? pdH('<span class="pd-muted" style="font-size:0.75rem;flex-shrink:0">已接入</span>') : '') + '</div>' +
          '<div class="pd-path" style="white-space:nowrap;overflow:hidden;text-overflow:ellipsis">' + esc(x.cwd) + ' · ' + listTime(x.updatedAt) + '</div></span></button>';
      }).join('') + '</div>' : pdH('<div class="pd-muted">电脑上没有找到 Claude Code 或 Codex 的会话</div>'), pdH('<button class="pd-btn" data-act="modal-close">取消</button>'));
    }).catch(function (er) { closeModal(); toast(er.message); });
  }

  /** importExternal：接入电脑上的会话；目录还不是工作区时先确认添加 */
  function importExternal(x) {
    if (x.session) {
      closeModal();
      api('POST', P + '/api/sessions/' + encodeURIComponent(x.session) + '/unhide').then(function (sess) {
        unhideSession(x.session);
        if (sess && sess.id) {
          var idx = -1;
          for (var i = 0; i < sessions.length; i++) { if (sessions[i].id === sess.id) { idx = i; break; } }
          if (idx >= 0) { sessions[idx] = sess; } else { sessions.push(sess); }
        }
        location.hash = 'chat/' + encodeURIComponent(x.session);
      }).catch(function (er) { toast((er && er.message) || pdT('暂时无法打开，请稍后再试')); });
      return;
    }
    api('POST', P + '/api/sessions/import', { kind: x.kind, agentSessionId: x.id, cwd: x.cwd, title: x.title }).then(function (s2) {
      closeModal();
      if (!session(s2.id)) { sessions.push(s2); }
      delete logs[s2.id];
      location.hash = 'chat/' + encodeURIComponent(s2.id);
    }).catch(function (er) {
      if (er.code !== 'no_workspace') { toast(er.message); return; }
      confirmBox(pdT('添加工作区'), '「' + esc(x.cwd) + pdT('」还不是工作区。添加后手机也能浏览这个文件夹，并接着这个会话聊。'), pdT('添加并继续'), function () {
        api('POST', P + '/api/ws', { path: x.cwd }).then(function () { importExternal(x); }).catch(function (e2) { toast(e2.message); });
      });
    });
  }

  /* ---------- 右侧 Claude 风格工作区侧栏（检查器 · 终端命令 · 代码审查 · HTML 渲染 · 工作区文件） ---------- */
  var reviewState = {
    open: false, sid: '', paneMode: 'inspector', mode: 'all', roundSeq: 0,
    files: [], rounds: [], git: false, loading: false, error: '',
    activePath: '', activeRef: '', viewTab: 'diff',
    wrap: false, search: '', showAll: false, expandedGaps: {},
    detail: null, detailLoading: false, customHtml: null,
    inspector: null, inspectorLoading: false,
    wsPath: '.', wsEntries: [], wsLoading: false,
    inspOpen: { mcp: false, mem: false, skills: false, conn: false }
  };

  function fmtTokens(n) {
    n = n || 0;
    if (n >= 1000000) { return (n / 1000000).toFixed(n % 1000000 === 0 ? 0 : 1) + 'M'; }
    if (n >= 1000) { return (n / 1000).toFixed(1) + 'K'; }
    return String(n);
  }

  function wrapHtmlDoc(raw) {
    var src = String(raw || '');
    if (/^\s*<svg[\s>]/i.test(src) && !/<html[\s>]/i.test(src)) {
      return '<!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">' +
        '<style>html,body{margin:0;width:100%;height:100%;display:flex;align-items:center;justify-content:center;background:#ffffff;overflow:auto;}svg{max-width:100%;max-height:100%;height:auto;}</style>' +
        '</head><body>' + src + '</body></html>';
    }
    return src;
  }

  function syncReviewPanelDOM() {
    var pane = document.getElementById('review-pane');
    var resizer = document.getElementById('review-resizer');
    if (!pane || !resizer) { return; }
    var r = route();
    var show = !!(reviewState.open && r.page === 'chat' && !r.file);
    pane.hidden = !show;
    resizer.hidden = !show;
    document.body.classList.toggle('pd-review-open', show);
    if (show) {
      var savedW = load('pd.reviewW', 0);
      if (savedW && !isPhoneLayout()) { pane.style.width = savedW + 'px'; } else { pane.style.width = ''; }
      renderReviewPane();
    }
    if (r.page === 'chat' && !r.file) { renderHead(); }
  }

  function closeReviewPanel(silent) {
    reviewState.open = false;
    reviewState.customHtml = null;
    browserReset();
    if (!silent) { syncReviewPanelDOM(); }
  }

  /** browserReset：退出网页预览时清理全部标签，下次进入是干净的起始页 */
  function browserReset() {
    browserState.tabs = [{ id: 'tab-0', title: pdT('起始页'), kind: 'start' }];
    browserState.activeId = 'tab-0';
    browserState.seq = 1;
    browserState.discover.loaded = false;
    browserState.fullscreen = false;
    clearInterval(browserState.pollTimer);
  }

  function openHtmlPreview(titleText, rawHtml) {
    var r = route();
    var text = String(rawHtml || '');
    var isMermaid = /^\s*(graph|flowchart|sequenceDiagram|classDiagram|stateDiagram|erDiagram|gantt|pie|gitGraph|mindmap|timeline)\b/i.test(text);
    var tab = browserAddTab({
      title: titleText || (isMermaid ? 'Mermaid' : pdT('HTML 渲染')),
      kind: isMermaid ? 'mermaid' : 'html',
      html: text
    });
    reviewState.open = true;
    reviewState.sid = r.sid || '';
    reviewState.paneMode = 'preview';
    reviewState.customHtml = null;
    syncReviewPanelDOM();
    if (tab && !browserState.discover.loaded) { loadBrowserDiscover(reviewState.sid); }
  }

  /* ---------- 多标签网页 / Vue / React / SVG / Mermaid 渲染浏览器 ---------- */
  var browserState = {
    seq: 1,
    tabs: [{ id: 'tab-0', title: pdT('起始页'), kind: 'start' }],
    activeId: 'tab-0',
    viewport: 'desktop',
    fullscreen: false,
    discover: { sid: '', loaded: false, loading: false, files: [], projects: [], running: [] },
    pollTimer: null,
    autoPending: {},
    autoDone: {},
    autoBusy: {},
    autoTimer: {}
  };

  function browserActiveTab() {
    var hit = browserState.tabs.filter(function (t) { return t.id === browserState.activeId; })[0];
    return hit || browserState.tabs[0] || null;
  }

  function browserAddTab(spec) {
    var tab = Object.assign({ id: 'tab-' + (browserState.seq++), title: pdT('新标签页'), kind: 'start' }, spec || {});
    browserState.tabs.push(tab);
    browserState.activeId = tab.id;
    return tab;
  }

  function normalizeBrowserUrl(raw) {
    var t = String(raw || '').trim();
    if (!t) { return ''; }
    if (/^https?:\/\//i.test(t)) { return t; }
    if (/^(localhost|127\.0\.0\.1)(:\d+)?(\/|$)/i.test(t)) { return 'http://' + t; }
    if (/^[\w.-]+\.[a-z]{2,}(\/|$)/i.test(t)) { return 'https://' + t; }
    return 'https://www.baidu.com/s?wd=' + encodeURIComponent(t);
  }

  function browserOpenUrl(raw, titleText, inCurrent) {
    var input = String(raw || '').trim();
    if (!input) { return; }
    var mPort = input.match(/^https?:\/\/(?:localhost|127\.0\.0\.1):(\d+)(\/.*)?$/i);
    if (mPort) {
      var p = parseInt(mPort[1], 10);
      if (p >= 1024 && p <= 65535) { browserOpenPort(p, titleText || ('localhost:' + p), '', inCurrent); return; }
    }
    var url = normalizeBrowserUrl(input);
    var host = titleText;
    if (!host) { try { host = new URL(url).hostname || url; } catch (e) { host = url; } }
    var cur = browserActiveTab();
    if ((inCurrent || (cur && cur.kind === 'start')) && cur) {
      cur.kind = 'url'; cur.url = url; cur.title = host;
    } else {
      browserAddTab({ kind: 'url', url: url, title: host });
    }
    renderBrowserUI();
  }

  function browserOpenPort(port, titleText, devId, inCurrent) {
    var existing = browserState.tabs.filter(function (t) { return t.kind === 'port' && t.port === port; })[0];
    if (existing) {
      existing.devId = devId || existing.devId || '';
      if (titleText) { existing.title = titleText; }
      browserState.activeId = existing.id;
      renderBrowserUI();
      return;
    }
    var cur = browserActiveTab();
    if ((inCurrent || (cur && cur.kind === 'start')) && cur) {
      cur.kind = 'port'; cur.port = port; cur.devId = devId || ''; cur.title = titleText || (':' + port);
    } else {
      browserAddTab({ kind: 'port', port: port, devId: devId || '', title: titleText || (':' + port) });
    }
    renderBrowserUI();
  }

  function browserOpenWsFile(wsId, relPath, kind, titleText, base) {
    if (kind === 'mermaid') {
      api('GET', documentBase(wsId) + '/document-source' + documentQuery(relPath)).then(function (res) {
        browserAddTab({ kind: 'mermaid', wsId: wsId, relPath: relPath, title: titleText || relPath.split('/').pop(), html: (res && res.text) || '' });
        renderBrowserUI();
      }).catch(function (er) { toast(er.message); });
      return;
    }
    var title = titleText || relPath.split('/').pop();
    var body = { workspaceId: wsId, path: relPath };
    if (base) { body.base = base; }
    api('POST', P + '/api/preview/site', body).then(function (site) {
      browserAddTab({
        kind: 'site', wsId: wsId, relPath: relPath, title: title,
        siteId: (site && site.id) || '', siteUrl: (site && site.url) || '', entry: (site && site.entry) || relPath.split('/').pop()
      });
      renderBrowserUI();
    }).catch(function (er) {
      // 独立预览端口失败时退回旧的单文件托管，至少相对路径依赖还能加载
      browserAddTab({ kind: 'ws', wsId: wsId, relPath: relPath, title: title });
      renderBrowserUI();
      toast(er.message);
    });
  }

  /** openWorkspaceFilePreview：在工作区浏览器里按站点根渲染文件，而不是把源码塞进 srcdoc */
  function openWorkspaceFilePreview(wsId, relPath, titleText, base) {
    var r = route();
    browserOpenWsFile(wsId, relPath, 'html', titleText, base);
    reviewState.open = true;
    reviewState.sid = r.sid || '';
    reviewState.paneMode = 'preview';
    reviewState.customHtml = null;
    syncReviewPanelDOM();
  }

  function loadBrowserDiscover(sid) {
    browserState.discover.loading = true;
    browserState.discover.sid = sid || '';
    var s = sid ? session(sid) : null;
    var q = sid && s && s.workspaceId ? ('?session=' + encodeURIComponent(sid)) : '';
    api('GET', P + '/api/preview/discover' + q).then(function (d) {
      browserState.discover = {
        sid: sid || '', loaded: true, loading: false,
        files: (d && d.files) || [], projects: (d && d.projects) || [], running: (d && d.running) || []
      };
      var onlyStart = browserState.tabs.length === 1 && browserState.tabs[0].kind === 'start';
      if (onlyStart) {
        var r0 = browserState.discover.running[0];
        var p0 = browserState.discover.projects[0];
        if (r0 && r0.port) {
          browserAddTab({ kind: 'port', port: r0.port, devId: r0.id || '', title: r0.name || (':' + r0.port) });
        } else if (p0 && p0.distPath) {
          browserOpenWsFile(p0.wsId, p0.distPath, 'html', p0.name || 'App');
        }
      }
      if (reviewState.open && reviewState.paneMode === 'preview') { renderBrowserUI(); }
    }).catch(function () {
      browserState.discover.loading = false;
      browserState.discover.loaded = true;
      if (reviewState.open && reviewState.paneMode === 'preview') { renderBrowserUI(); }
    });
  }

  function browserStartProject(idx) {
    var p = (browserState.discover.projects || [])[idx];
    if (!p) { return; }
    toast(pdT('正在启动前端开发服务…'));
    api('POST', P + '/api/preview/dev/start', { workspaceId: p.wsId, dir: p.relDir, script: p.defaultScript || 'dev' }).then(function (dev) {
      loadBrowserDiscover(reviewState.sid);
      if (dev && dev.port > 0) {
        browserOpenPort(dev.port, p.name, dev.id);
      } else if (dev && dev.id) {
        clearInterval(browserState.pollTimer);
        var tries = 0;
        browserState.pollTimer = setInterval(function () {
          if (++tries > 15) { clearInterval(browserState.pollTimer); return; }
          api('GET', P + '/api/preview/dev/' + encodeURIComponent(dev.id)).then(function (st) {
            if (st && st.port > 0) {
              clearInterval(browserState.pollTimer);
              loadBrowserDiscover(reviewState.sid);
              browserOpenPort(st.port, p.name, dev.id);
            } else if (st && !st.running) {
              clearInterval(browserState.pollTimer);
              toast(pdT('启动失败：') + (st.error || ''));
            }
          }).catch(function () {});
        }, 2000);
      }
    }).catch(function (er) { toast(er.message); });
  }

  function ensurePreviewPane(sid) {
    reviewState.open = true;
    reviewState.sid = sid;
    reviewState.paneMode = 'preview';
    reviewState.customHtml = null;
    syncReviewPanelDOM();
  }

  function openAutoSite(sid, site) {
    var relPath = site.relPath || '';
    var existing = browserState.tabs.filter(function (t) {
      return t.kind === 'site' && t.wsId === site.wsId && t.relPath === relPath;
    })[0];
    if (existing) {
      existing.siteId = site.id || existing.siteId;
      existing.siteUrl = site.url || existing.siteUrl;
      existing.entry = site.entry || existing.entry;
      browserState.activeId = existing.id;
    } else {
      browserAddTab({
        kind: 'site', wsId: site.wsId, relPath: relPath, siteId: site.id,
        siteUrl: site.url, entry: site.entry || relPath.split('/').pop(),
        title: relPath.split('/').pop() || pdT('HTML 渲染')
      });
    }
    ensurePreviewPane(sid);
    renderBrowserUI();
  }

  function openAutoDev(sid, dev, project) {
    var name = (project && project.name) || dev.name || 'App';
    if (!dev.port && !dev.id) { return; }
    if (dev.port) {
      var cur = browserActiveTab();
      if (cur && cur.kind === 'port' && cur.port === dev.port && reviewState.open && reviewState.paneMode === 'preview') {
        // 开发服务自己有热更新，不重复刷新页面
        return;
      }
      browserOpenPort(dev.port, name, dev.id);
      ensurePreviewPane(sid);
      renderBrowserUI();
      return;
    }
    ensurePreviewPane(sid);
    var tries = 0;
    var timer = setInterval(function () {
      if (++tries > 20) { clearInterval(timer); return; }
      api('GET', P + '/api/preview/dev/' + encodeURIComponent(dev.id)).then(function (st) {
        if (st && st.port > 0) {
          clearInterval(timer);
          browserOpenPort(st.port, name, dev.id);
          ensurePreviewPane(sid);
          renderBrowserUI();
        } else if (st && !st.running) {
          clearInterval(timer);
        }
      }).catch(function () {});
    }, 1000);
  }

  /** scheduleAutoPreview：Agent 改完网页后自动打开内置预览，避免在工作区里手动翻文件 */
  function scheduleAutoPreview(sid) {
    if (!sid || browserState.autoBusy[sid]) { return; }
    clearTimeout(browserState.autoTimer[sid]);
    browserState.autoTimer[sid] = setTimeout(function () { runAutoPreview(sid); }, 700);
  }

  function runAutoPreview(sid) {
    var seq = browserState.autoPending[sid] || 0;
    if (!seq || browserState.autoDone[sid] === seq) { return; }
    var s = session(sid), r = route();
    if (!s || s.state === 'running') { return; }
    if (r.page !== 'chat' || r.sid !== sid || document.visibilityState !== 'visible') { return; }
    browserState.autoBusy[sid] = true;
    api('POST', P + '/api/preview/auto', { sessionId: sid }).then(function (res) {
      browserState.autoDone[sid] = seq;
      var t = res && res.target;
      if (!t) { return; }
      if (t.kind === 'site' && t.site) { openAutoSite(sid, t.site); }
      else if (t.kind === 'dev' && t.dev) { openAutoDev(sid, t.dev, t.project); }
    }).catch(function () {
      browserState.autoDone[sid] = seq;
    }).then(function () {
      browserState.autoBusy[sid] = false;
      if (browserState.autoPending[sid] && browserState.autoDone[sid] !== browserState.autoPending[sid]) { scheduleAutoPreview(sid); }
    });
  }

  function wrapMermaidPreviewDoc(code) {
    return '<!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">' +
      '<style>html,body{margin:0;padding:16px;background:#ffffff;display:flex;justify-content:center;align-items:flex-start;min-height:100vh;box-sizing:border-box;}svg{max-width:100%;height:auto;}</style>' +
      '<script src="/admin/mermaid.min.js"></script></head><body><div id="out"></div><script>' +
      'var CODE=' + JSON.stringify(String(code || '')) + ';' +
      'window.addEventListener("load",function(){try{mermaid.initialize({startOnLoad:false,theme:"default",securityLevel:"strict"});mermaid.render("m",CODE).then(function(r){document.getElementById("out").innerHTML=r.svg;}).catch(function(e){document.getElementById("out").innerHTML="<pre>"+String(e)+"</pre>";});}catch(e){document.getElementById("out").textContent=CODE;}});' +
      '</script></body></html>';
  }

  function encodePath(p) { return String(p || '').split('/').filter(Boolean).map(encodeURIComponent).join('/'); }

  function browserTabAddress(t) {
    if (!t || t.kind === 'start') { return ''; }
    if (t.kind === 'url') { return t.url || ''; }
    if (t.kind === 'ws' || t.kind === 'site') { return '/' + (t.relPath || ''); }
    if (t.kind === 'port') { return 'http://localhost:' + t.port + '/'; }
    return t.title || '';
  }

  function browserFrameSrc(t) {
    if (!t) { return ''; }
    if (t.kind === 'site') { return t.siteUrl ? (t.siteUrl + encodePath(t.entry)) : (P + '/api/preview/ws/' + encodeURIComponent(t.wsId) + '/' + t.relPath); }
    if (t.kind === 'ws') { return P + '/api/preview/ws/' + encodeURIComponent(t.wsId) + '/' + t.relPath; }
    // 开发服务直接用自己的端口作为页面根，Vite/React 的 /src、/@vite 等绝对路径才能正常加载
    if (t.kind === 'port') { return 'http://localhost:' + t.port + '/'; }
    if (t.kind === 'url') { return P + '/api/preview/web?ua=' + encodeURIComponent(browserState.viewport) + '&url=' + encodeURIComponent(t.url); }
    return '';
  }

  function buildBrowserInnerHtml(fullscreen) {
    var cur = browserActiveTab();
    var isAndroid = browserState.viewport === 'android';
    var tabsHtml = browserState.tabs.map(function (t) {
      var on = cur && cur.id === t.id ? ' active' : '';
      var ic = t.kind === 'start' ? 'layout-grid' : (t.kind === 'port' ? 'sparkles' : ((t.kind === 'ws' || t.kind === 'site') ? 'file-code' : (t.kind === 'html' ? 'code' : 'globe')));
      return '<div class="pd-browser-tab' + on + '" data-act="br-tab" data-id="' + esc(t.id) + '">' +
        icon(ic, 13) + '<span class="pd-browser-tab-t">' + esc(t.title || pdT('标签页')) + '</span>' +
        '<span class="pd-browser-tab-x" data-act="br-close-tab" data-id="' + esc(t.id) + '" title="' + esc(pdT('关闭')) + '">' + icon('x', 12) + '</span></div>';
    }).join('') + '<button type="button" class="pd-icon-btn" data-act="br-new-tab" title="' + esc(pdT('新建标签页')) + '">' + icon('plus', 15) + '</button>' +
      '<div class="pd-browser-tabacts">' +
      '<button type="button" class="pd-icon-btn" data-act="br-reload" title="' + esc(pdT('刷新')) + '" aria-label="' + esc(pdT('刷新')) + '">' + icon('refresh-cw', 14) + '</button>' +
      '<button type="button" class="pd-browser-vp' + (isAndroid ? ' android' : '') + '" data-act="br-viewport" title="' + esc(pdT('切换安卓/电脑浏览器尺寸')) + '">' +
      icon(isAndroid ? 'smartphone' : 'monitor', 14) + '<span>' + esc(isAndroid ? pdT('安卓尺寸') : pdT('电脑尺寸')) + '</span></button>' +
      '</div>';
    var searchBox = '<div class="pd-browser-search-box">' +
      icon('search', 16) +
      '<input class="pd-browser-search-inp" id="pd-browser-search" placeholder="' + esc(pdT('搜索网页或输入网址…')) + '">' +
      '<button type="button" class="pd-btn pd-btn-primary pd-btn-sm" data-act="br-search-go">' + esc(pdT('搜索')) + '</button>' +
      '</div>';

    var bodyHtml = '';
    if (!cur || cur.kind === 'start') {
      var d = browserState.discover;
      var runningHtml = (d.running || []).length ? '<div><div class="pd-browser-sec-t">' + esc(pdT('运行中的前端服务')) + '</div><div class="pd-browser-card">' +
        d.running.map(function (rv) {
          return '<div class="pd-browser-row"><div class="pd-browser-row-main"><div class="pd-browser-row-name">' + esc(rv.name + (rv.port ? ' (:' + rv.port + ')' : '')) + '</div><div class="pd-browser-row-sub">' + esc(rv.relDir + ' · ' + rv.script) + '</div></div>' +
            (rv.port ? '<button type="button" class="pd-btn pd-btn-primary pd-btn-sm" data-act="br-open-port" data-port="' + rv.port + '" data-title="' + esc(rv.name) + '">' + esc(pdT('打开')) + '</button>' : '') +
            '<button type="button" class="pd-icon-btn" data-act="br-stop-dev" data-id="' + esc(rv.id) + '" title="' + esc(pdT('停止')) + '">' + icon('square', 14) + '</button></div>';
        }).join('') + '</div></div>' : '';

      var projHtml = (d.projects || []).length ? '<div><div class="pd-browser-sec-t">' + esc(pdT('Vue / React 前端工程')) + '</div><div class="pd-browser-card">' +
        d.projects.map(function (pj, i) {
          return '<div class="pd-browser-row"><span class="pd-browser-badge">' + esc(pj.framework || 'Web') + '</span><div class="pd-browser-row-main"><div class="pd-browser-row-name">' + esc(pj.name) + '</div><div class="pd-browser-row-sub">' + esc(pj.relDir) + '</div></div>' +
            (pj.distPath ? '<button type="button" class="pd-btn pd-btn-sm" data-act="br-open-ws" data-ws="' + esc(pj.wsId) + '" data-path="' + esc(pj.distPath) + '" data-kind="html" data-title="' + esc(pj.name + ' (dist)') + '">dist</button>' : '') +
            '<button type="button" class="pd-btn pd-btn-primary pd-btn-sm" data-act="br-start-proj" data-i="' + i + '">' + esc(pj.active ? pdT('打开') : pdT('启动')) + '</button></div>';
        }).join('') + '</div></div>' : '';

      var hasAny = !!(runningHtml || projHtml);
      bodyHtml = hasAny
        ? ('<div class="pd-browser-start">' + searchBox + runningHtml + projHtml + '</div>')
        : ('<div class="pd-browser-search-empty">' + searchBox + '</div>');
    } else {
      var frameHtml = '<iframe class="pd-html-frame" id="pd-browser-iframe' + (fullscreen ? '-full' : '') + '" sandbox="allow-scripts allow-same-origin allow-forms allow-popups allow-modals" referrerpolicy="no-referrer"></iframe>';
      bodyHtml = '<div class="pd-browser-stage">' + (isAndroid ? '<div class="pd-browser-phone">' + frameHtml + '</div>' : frameHtml) + '</div>';
    }
    return '<div class="pd-browser-wrap"><div class="pd-browser-tabs">' + tabsHtml + '</div>' + bodyHtml + '</div>';
  }

  function applyBrowserFrame(container, fullscreen) {
    var cur = browserActiveTab();
    if (!cur || cur.kind === 'start') { return; }
    var frame = container.querySelector('#pd-browser-iframe' + (fullscreen ? '-full' : ''));
    if (!frame) { return; }
    // 独立站点端口 / 开发端口跨源加载，可放开 same-origin；源码 srcdoc 与旧接口和管理页同源，必须隔离
    if (cur.kind === 'site' || cur.kind === 'port') {
      frame.setAttribute('sandbox', 'allow-scripts allow-same-origin allow-forms allow-popups allow-modals');
    } else {
      frame.setAttribute('sandbox', 'allow-scripts allow-forms allow-popups');
    }
    if (cur.kind === 'html') {
      frame.removeAttribute('src');
      frame.srcdoc = wrapHtmlDoc(cur.html);
    } else if (cur.kind === 'mermaid') {
      frame.removeAttribute('src');
      frame.srcdoc = wrapMermaidPreviewDoc(cur.html);
    } else {
      frame.removeAttribute('srcdoc');
      var src = browserFrameSrc(cur);
      if (src && !fullscreen && route().web === true && container.closest && container.closest('#doc-preview-body.pd-doc-web-body') && (cur.kind === 'site' || cur.kind === 'ws')) {
        src += (src.indexOf('?') >= 0 ? '&' : '?') + '_pd_bridge=1';
      }
      if (src && frame.getAttribute('src') !== src) { frame.src = src; }
    }
  }

  function renderBrowserUI() {
    if (browserState.fullscreen && modalRoot.querySelector('#pd-browser-full')) {
      var wrap = modalRoot.querySelector('#pd-browser-full');
      wrap.innerHTML = buildBrowserInnerHtml(true);
      applyBrowserFrame(wrap, true);
    }
    var page = document.getElementById('pd-browser-page');
    if (page) {
      page.innerHTML = buildBrowserInnerHtml(false);
      applyBrowserFrame(page, false);
    }
    if (reviewState.open && reviewState.paneMode === 'preview') {
      renderReviewPane();
    }
  }

  function openBrowserModal() {
    browserState.fullscreen = true;
    var cur = browserActiveTab();
    modalRoot.innerHTML = '<div class="pd-scrim"><div class="pd-dialog pd-dialog-wide pd-dialog-full" role="dialog" aria-modal="true" aria-label="' + esc(pdT('网页渲染浏览器')) + '">' +
      '<div class="pd-dialog-head"><div class="pd-dialog-title">' + esc((cur && cur.title) || pdT('网页渲染浏览器')) + '</div><button class="pd-icon-btn" data-act="br-modal-close" aria-label="' + esc(pdT('关闭')) + '">' + icon('x', 18) + '</button></div>' +
      '<div class="pd-modal-body pd-html-modal-body" id="pd-browser-full"></div></div></div>';
    var wrap = modalRoot.querySelector('#pd-browser-full');
    wrap.innerHTML = buildBrowserInnerHtml(true);
    applyBrowserFrame(wrap, true);
    if (!browserState.discover.loaded) { loadBrowserDiscover(reviewState.sid || route().sid || ''); }
  }

  function openReviewPanel(sid, opts) {
    opts = opts || {};
    reviewState.open = true;
    reviewState.sid = sid;
    reviewState.customHtml = null;
    if (opts.paneMode) { reviewState.paneMode = opts.paneMode; }
    else if (opts.path || opts.ref || opts.tab === 'diff') { reviewState.paneMode = opts.tab === 'preview' ? 'preview' : 'diff'; }
    else if (!opts.keepMode) { reviewState.paneMode = reviewState.paneMode || 'inspector'; }
    if (opts.path) { reviewState.activePath = opts.path; }
    if (typeof opts.ref === 'string') { reviewState.activeRef = opts.ref; }
    if (opts.tab) { reviewState.viewTab = opts.tab; }
    if (opts.mode) { reviewState.mode = opts.mode; }
    if (opts.roundSeq) { reviewState.roundSeq = opts.roundSeq; }
    syncReviewPanelDOM();
    loadInspectorData(sid, true);
    if (reviewState.paneMode === 'diff' || reviewState.paneMode === 'preview') {
      loadReviewOverview(sid, !!opts.keepSelection);
    } else if (reviewState.paneMode === 'files') {
      loadReviewWorkspaceFiles(sid, reviewState.wsPath || '.');
    }
  }

  function loadInspectorData(sid, silent) {
    if (!sid) { return Promise.resolve(); }
    if (!silent) { reviewState.inspectorLoading = true; renderReviewPane(); }
    return api('GET', P + '/api/sessions/' + encodeURIComponent(sid) + '/inspector').then(function (d) {
      if (reviewState.sid !== sid) { return; }
      reviewState.inspectorLoading = false;
      reviewState.inspector = d || null;
      if (reviewState.open && reviewState.paneMode === 'inspector') { renderReviewPane(); }
      else if (reviewState.open) {
        var b = document.getElementById('review-changes-badge');
        var ch = d && d.changes;
        if (b && ch && (ch.added || ch.removed)) { b.textContent = '+' + ch.added + ' -' + ch.removed; b.hidden = false; }
      }
    }).catch(function () {
      if (reviewState.sid === sid) { reviewState.inspectorLoading = false; }
    });
  }

  function loadReviewWorkspaceFiles(sid, relPath) {
    var s = session(sid);
    if (!s || !s.workspaceId) { reviewState.wsEntries = []; reviewState.wsLoading = false; renderReviewPane(); return; }
    var targetPath = relPath || (s.cwd && s.cwd !== '.' ? s.cwd : '.');
    reviewState.wsPath = targetPath;
    reviewState.wsLoading = true;
    renderReviewPane();
    api('GET', P + '/api/ws/' + encodeURIComponent(s.workspaceId) + '/list?path=' + encodeURIComponent(targetPath)).then(function (entries) {
      if (reviewState.sid !== sid) { return; }
      reviewState.wsLoading = false;
      reviewState.wsEntries = entries || [];
      renderReviewPane();
    }).catch(function (er) {
      if (reviewState.sid !== sid) { return; }
      reviewState.wsLoading = false;
      reviewState.wsEntries = [];
      toast(er.message || pdT('无法列出目录'));
      renderReviewPane();
    });
  }

  function reviewTopBarHtml(sid) {
    var insp = reviewState.inspector;
    var ch = insp && insp.changes;
    var diffCount = ch && ch.count ? ('+' + (ch.added || 0) + ' -' + (ch.removed || 0)) : '';
    var hasHtmlPreview = !!(reviewState.customHtml || (reviewState.detail && reviewState.detail.isHtml));
    var btn = function (mode, ic, tip, badge) {
      var active = reviewState.paneMode === mode ? ' active' : '';
      return '<button type="button" class="pd-icon-btn pd-rnav-btn' + active + '" data-act="review-mode" data-mode="' + mode + '" title="' + esc(tip) + '" aria-label="' + esc(tip) + '">' +
        icon(ic, 16) + (badge ? '<span class="pd-rnav-badge" id="review-changes-badge">' + esc(badge) + '</span>' : '') + '</button>';
    };
    return '<div class="pd-review-head pd-review-navhead">' +
      '<div class="pd-rnav">' +
      btn('inspector', 'list', pdT('会话检查器（环境 · 上下文 · 改动）')) +
      btn('terminal', 'terminal', pdT('命令执行记录与终端')) +
      btn('diff', 'file-diff', pdT('代码差异审查'), diffCount) +
      btn('preview', 'globe', pdT('网页渲染浏览器（HTML · Vue/React · 外部网页）')) +
      btn('files', 'folder', pdT('工作区文件')) +
      '</div><div class="pd-review-acts">' +
      '<button type="button" class="pd-icon-btn" data-act="review-refresh" title="' + esc(pdT('刷新')) + '" aria-label="' + esc(pdT('刷新')) + '">' + icon('refresh-cw', 15) + '</button>' +
      '<button type="button" class="pd-icon-btn" data-act="review-close" title="' + esc(pdT('关闭')) + '" aria-label="' + esc(pdT('关闭')) + '">' + icon('x', 16) + '</button>' +
      '</div></div>';
  }

  function renderInspectorBody(sid) {
    var d = reviewState.inspector;
    if (reviewState.inspectorLoading && !d) { return '<div class="pd-empty">' + esc(pdT('正在读取会话上下文…')) + '</div>'; }
    if (!d) { return '<div class="pd-empty">' + esc(pdT('点击刷新读取会话详情')) + '</div>'; }
    var env = d.environment || {}, ctx = d.context || {}, bd = ctx.breakdown || {}, conn = d.connectors || {}, ch = d.changes || {};
    var win = Math.max(1, ctx.contextWindow || 200000);
    var pct = function (v) { return ((v || 0) * 100 / win).toFixed(1) + '%'; };
    var wPct = function (v) { return Math.min(100, Math.max(0, (v || 0) * 100 / win)).toFixed(2) + '%'; };
    var segs = [
      { key: 'messages', color: '#3B82F6', label: pdT('对话消息'), val: bd.messages || 0 },
      { key: 'mcp', color: '#F97316', label: pdT('MCP 工具'), val: bd.mcpTools || 0 },
      { key: 'systools', color: '#10B981', label: pdT('系统工具'), val: bd.systemTools || 0 },
      { key: 'sysprompt', color: '#EAB308', label: pdT('系统提示词'), val: bd.systemPrompt || 0 },
      { key: 'skills', color: '#8B5CF6', label: 'Skills', val: bd.skills || 0 },
      { key: 'memory', color: '#64748B', label: pdT('记忆文件'), val: bd.memoryFiles || 0 }
    ];
    var barSegs = segs.map(function (g) {
      return g.val > 0 ? '<i style="width:' + wPct(g.val) + ';background:' + g.color + '" title="' + esc(g.label + ': ' + fmtTokens(g.val)) + '"></i>' : '';
    }).join('');

    var mcpList = (ctx.mcpServers || []).map(function (srv) {
      return '<div class="pd-insp-subrow"><span>' + esc(srv.name) + '</span><span class="pd-muted">' + esc(srv.source + ' · ' + srv.toolsCount + pdT(' 工具')) + '</span></div>';
    }).join('') || '<div class="pd-insp-empty">' + esc(pdT('未配置 MCP 工具')) + '</div>';

    var memList = (ctx.memoryFiles || []).map(function (mf) {
      return '<button type="button" class="pd-insp-subrow pd-insp-link" data-act="insp-open-mem" data-path="' + esc(mf.path) + '"><span>' + esc(mf.name) + '</span><span class="pd-muted">' + esc(fmtTokens(mf.tokens) + ' tok') + '</span></button>';
    }).join('') || '<div class="pd-insp-empty">' + esc(pdT('当前目录未检测到 CLAUDE.md / AGENTS.md')) + '</div>';

    var skillListHtml = (ctx.skills || []).length
      ? '<div class="pd-insp-chips">' + ctx.skills.map(function (n) { return '<span class="pd-insp-chip">' + esc(n) + '</span>'; }).join('') + '</div>'
      : '<div class="pd-insp-empty">' + esc(pdT('暂无启用的 Skill')) + '</div>';

    var connListHtml = (conn.items || []).map(function (c) {
      return '<div class="pd-insp-subrow"><span>' + esc(c.name) + '</span><span class="pd-muted">' + esc(c.detail) + '</span></div>';
    }).join('') || '<div class="pd-insp-empty">' + esc(pdT('暂无外部连接')) + '</div>';

    return '<div class="pd-insp-scroll">' +
      '<section class="pd-insp-sec">' +
      '<div class="pd-insp-title">' + esc(pdT('环境')) + '</div>' +
      '<div class="pd-insp-row">' + icon('monitor', 15) + '<span class="pd-insp-val">' + esc(env.hostName || pdT('本机电脑')) + '</span>' +
      '<button type="button" class="pd-icon-btn" data-act="head-model" title="' + esc(pdT('模型与设置')) + '">' + icon('settings', 14) + '</button></div>' +
      '<button type="button" class="pd-insp-row pd-insp-btn" data-act="review-mode" data-mode="files">' + icon('folder', 15) +
      '<span class="pd-insp-val">' + esc((env.workspaceName || pdT('工作区')) + (env.cwd && env.cwd !== '.' ? ' · ' + env.cwd : '')) + '</span>' + icon('chevron-right', 14) + '</button>' +
      (env.gitRepo ? '<div class="pd-insp-row">' + icon('git-branch', 15) + '<span class="pd-insp-val pd-mono">' + esc(env.branch || 'HEAD') + '</span></div>' : '') +
      '</section>' +

      '<section class="pd-insp-sec">' +
      '<div class="pd-insp-title">' + esc(pdT('上下文')) + '</div>' +
      '<div class="pd-ctx-head"><strong>' + (ctx.percent || 0) + '% ' + esc(pdT('已用')) + '</strong><span class="pd-muted pd-mono">' + fmtTokens(ctx.usedTokens) + ' / ' + fmtTokens(win) + '</span></div>' +
      '<div class="pd-ctx-bar">' + barSegs + '</div>' +
      '<div class="pd-ctx-legend">' +
      segs.map(function (g) {
        return '<div class="pd-ctx-lrow"><i class="pd-ctx-dot" style="background:' + g.color + '"></i><span class="pd-ctx-lname">' + esc(g.label) + '</span>' +
          '<span class="pd-ctx-ltok pd-mono">' + fmtTokens(g.val) + '</span><span class="pd-ctx-lpct pd-mono">' + pct(g.val) + '</span></div>';
      }).join('') +
      '<div class="pd-ctx-sep"></div>' +
      '<div class="pd-ctx-lrow"><i class="pd-ctx-dot muted"></i><span class="pd-ctx-lname">' + esc(pdT('压缩缓冲')) + '</span><span class="pd-ctx-ltok pd-mono">' + fmtTokens(ctx.compactBufferTokens || 0) + '</span><span class="pd-ctx-lpct pd-mono">' + pct(ctx.compactBufferTokens || 0) + '</span></div>' +
      '<div class="pd-ctx-lrow"><i class="pd-ctx-dot free"></i><span class="pd-ctx-lname">' + esc(pdT('可用余量')) + '</span><span class="pd-ctx-ltok pd-mono">' + fmtTokens(ctx.freeTokens || 0) + '</span><span class="pd-ctx-lpct pd-mono">' + pct(ctx.freeTokens || 0) + '</span></div>' +
      '</div>' +
      '<details class="pd-insp-fold"' + (reviewState.inspOpen.mcp ? ' open' : '') + ' data-insp-fold="mcp"><summary>' + icon('chevron-right', 14) + '<span>' + esc(pdT('MCP 工具')) + '</span><span class="pd-muted pd-mono">' + (ctx.mcpToolsTotal || 0) + '</span></summary>' + mcpList + '</details>' +
      '<details class="pd-insp-fold"' + (reviewState.inspOpen.mem ? ' open' : '') + ' data-insp-fold="mem"><summary>' + icon('chevron-right', 14) + '<span>' + esc(pdT('记忆文件')) + '</span><span class="pd-muted pd-mono">' + (ctx.memoryFiles ? ctx.memoryFiles.length : 0) + '</span></summary>' + memList + '</details>' +
      '<details class="pd-insp-fold"' + (reviewState.inspOpen.skills ? ' open' : '') + ' data-insp-fold="skills"><summary>' + icon('chevron-right', 14) + '<span>Skills</span><span class="pd-muted pd-mono">' + (ctx.skills ? ctx.skills.length : 0) + '</span></summary>' + skillListHtml + '</details>' +
      (ctx.canCompact ? '<div class="pd-insp-actions"><button type="button" class="pd-btn" data-act="compact-session">' + icon('minimize-2', 14) + '<span>' + esc(pdT('压缩会话（Compact）')) + '</span></button></div>' : '') +
      '</section>' +

      '<section class="pd-insp-sec">' +
      '<details class="pd-insp-fold pd-insp-conn"' + (reviewState.inspOpen.conn ? ' open' : '') + ' data-insp-fold="conn"><summary><span class="pd-insp-title-in">' + esc(pdT('连接与扩展')) + '</span>' + icon('chevron-right', 14) + '<span class="pd-muted" style="margin-left:auto">' + (conn.count || 0) + ' ' + esc(pdT('已连接')) + '</span></summary>' + connListHtml + '</details>' +
      '</section>' +

      '<section class="pd-insp-sec">' +
      '<div class="pd-insp-title">' + esc(pdT('文件改动')) + '</div>' +
      '<div class="pd-insp-changes-row">' +
      '<button type="button" class="pd-insp-diffstat" data-act="review-mode" data-mode="diff">' + icon('file-diff', 15) +
      '<span class="pd-add pd-mono">+' + (ch.added || 0) + '</span><span class="pd-del pd-mono">-' + (ch.removed || 0) + '</span>' +
      '<span class="pd-muted">(' + (ch.count || 0) + pdT(' 个文件') + ')</span></button>' +
      '<button type="button" class="pd-btn" data-act="review-mode" data-mode="diff">' + esc(pdT('审查改动')) + '</button>' +
      '</div></section></div>';
  }

  function renderReviewTerminalBody(sid) {
    var lg = logs[sid];
    var items = lg && lg.loaded ? buildItems(lg.events, (session(sid) || {}).state) : [];
    var cmds = items.filter(function (x) { return x.t === 'tool' && (x.kind === 'command' || x.kind === 'exec' || x.kind === 'bash' || x.kind === 'shell'); });
    var headAct = '<div class="pd-insp-term-bar"><span>' + esc(pdT('会话命令记录（') + cmds.length + '）') + '</span>' +
      '<button type="button" class="pd-btn" data-act="insp-open-term">' + icon('terminal', 14) + '<span>' + esc(pdT('新建交互终端')) + '</span></button></div>';
    if (!cmds.length) {
      return headAct + '<div class="pd-empty">' + esc(pdT('本会话暂未执行命令')) + '</div>';
    }
    return headAct + '<div class="pd-insp-scroll pd-insp-cmd-list">' + cmds.slice().reverse().map(function (c) {
      var cmdLine = c.input && typeof c.input.command === 'string' ? c.input.command : c.summary;
      return '<div class="pd-insp-cmd-card' + (c.error ? ' err' : '') + '">' +
        '<div class="pd-insp-cmd-top">' + icon(c.done ? (c.error ? 'circle-x' : 'check') : 'loader', 13) +
        '<code class="pd-mono">' + esc(cmdLine) + '</code></div>' +
        (c.output ? '<pre class="pd-insp-cmd-out">' + esc(c.output) + '</pre>' : '') + '</div>';
    }).join('') + '</div>';
  }

  function renderReviewFilesBody(sid) {
    var s = session(sid);
    if (!s || !s.workspaceId) { return '<div class="pd-empty">' + esc(pdT('当前会话没有关联工作区')) + '</div>'; }
    var cur = reviewState.wsPath || '.';
    var up = cur === '.' ? '' : (cur.indexOf('/') >= 0 ? cur.replace(/\/[^/]+$/, '') : '.');
    var bar = '<div class="pd-insp-term-bar"><span class="pd-mono" style="overflow:hidden;text-overflow:ellipsis">' + esc(cur === '.' ? (workspaceLabel(s.workspaceId) + ' /') : cur) + '</span>' +
      (up ? '<button type="button" class="pd-btn" data-act="insp-ws-dir" data-path="' + esc(up) + '">' + icon('arrow-up', 14) + esc(pdT('上一级')) + '</button>' : '') + '</div>';
    if (reviewState.wsLoading) { return bar + '<div class="pd-empty">' + esc(pdT('正在加载目录…')) + '</div>'; }
    if (!reviewState.wsEntries.length) { return bar + '<div class="pd-empty">' + esc(pdT('目录为空')) + '</div>'; }
    return bar + '<div class="pd-insp-scroll">' + reviewState.wsEntries.map(function (ent) {
      var isHtml = !ent.isDir && /\.(html?|svg)$/i.test(ent.name || '');
      return '<div class="pd-insp-frow">' +
        '<button type="button" class="pd-insp-fbtn" data-act="' + (ent.isDir ? 'insp-ws-dir' : 'insp-ws-file') + '" data-path="' + esc(ent.path) + '">' +
        icon(ent.isDir ? 'folder' : (isHtml ? 'globe' : 'file-text'), 15) +
        '<span class="pd-insp-fname">' + esc(ent.name) + '</span></button>' +
        (isHtml ? '<button type="button" class="pd-icon-btn" data-act="insp-ws-html" data-path="' + esc(ent.path) + '" title="' + esc(pdT('HTML 实时渲染')) + '">' + icon('eye', 14) + '</button>' : '') +
        '</div>';
    }).join('') + '</div>';
  }

  function loadReviewOverview(sid, keepSelection) {
    reviewState.loading = true;
    reviewState.error = '';
    if (reviewState.open) { renderReviewPane(); }
    api('GET', P + '/api/sessions/' + encodeURIComponent(sid) + '/review').then(function (data) {
      if (reviewState.sid !== sid) { return; }
      reviewState.loading = false;
      reviewState.git = !!(data && data.git);
      reviewState.files = (data && data.files) || [];
      reviewState.rounds = (data && data.rounds) || [];
      var list = currentReviewFiles();
      if (!list.length && reviewState.mode === 'all' && reviewState.rounds.length) {
        reviewState.mode = 'round';
        reviewState.roundSeq = reviewState.rounds[reviewState.rounds.length - 1].seq;
        list = currentReviewFiles();
      }
      if (reviewState.mode === 'round' && reviewState.rounds.length && !reviewState.rounds.some(function (r) { return r.seq === reviewState.roundSeq; })) {
        reviewState.roundSeq = reviewState.rounds[reviewState.rounds.length - 1].seq;
        list = currentReviewFiles();
      }
      if (!keepSelection || !reviewState.activePath) {
        if (!reviewState.activePath && list.length) {
          reviewState.activePath = list[0].path;
          reviewState.activeRef = reviewState.mode === 'round' ? (list[0].ref || '') : '';
        }
      }
      var match = list.filter(function (f) { return f.path === reviewState.activePath; })[0];
      if (match && reviewState.mode === 'round' && !reviewState.activeRef) {
        reviewState.activeRef = match.ref || '';
      }
      renderReviewPane();
      if (reviewState.activePath) {
        loadReviewDetail(sid, reviewState.activePath, reviewState.activeRef);
      }
    }).catch(function (er) {
      if (reviewState.sid !== sid) { return; }
      reviewState.loading = false;
      reviewState.error = errText(er, pdT('无法加载改动清单'));
      renderReviewPane();
    });
  }

  function currentReviewFiles() {
    if (reviewState.mode === 'round' && reviewState.rounds.length) {
      var rnd = reviewState.rounds.filter(function (r) { return r.seq === reviewState.roundSeq; })[0] || reviewState.rounds[reviewState.rounds.length - 1];
      return rnd ? (rnd.files || []) : [];
    }
    return reviewState.files || [];
  }

  function loadReviewDetail(sid, filePath, ref) {
    if (!filePath && !ref) { return; }
    reviewState.detailLoading = true;
    reviewState.expandedGaps = {};
    reviewState.showAll = false;
    reviewState.error = '';
    renderReviewPane();
    var q = '?path=' + encodeURIComponent(filePath || '') + (ref ? '&ref=' + encodeURIComponent(ref) : '');
    api('GET', P + '/api/sessions/' + encodeURIComponent(sid) + '/diff-detail' + q).then(function (d) {
      if (reviewState.sid !== sid || reviewState.activePath !== filePath) { return; }
      reviewState.detailLoading = false;
      reviewState.detail = d || null;
      if (d && d.isHtml && (d.after || d.before)) { reviewState.viewTab = 'preview'; }
      if (d && !d.isHtml && reviewState.viewTab === 'preview') { reviewState.viewTab = 'diff'; }
      renderReviewPane();
    }).catch(function (er) {
      if (reviewState.sid !== sid) { return; }
      reviewState.detailLoading = false;
      reviewState.detail = null;
      reviewState.error = errText(er, pdT('无法读取文件差异'));
      renderReviewPane();
    });
  }

  function buildExpandableDiffHtml(detail) {
    var diffText = String((detail && detail.diff) || '');
    var rawAfter = String((detail && detail.after) || '').replace(/\r\n?/g, '\n');
    if (rawAfter.slice(-1) === '\n') { rawAfter = rawAfter.slice(0, -1); }
    var afterLines = rawAfter ? rawAfter.split('\n') : [];
    var rows = [];
    function emitCtxGap(gapId, startNew, count, oldStart) {
      if (count <= 0 || !afterLines.length) { return; }
      var expanded = reviewState.showAll || !!reviewState.expandedGaps[gapId];
      if (!expanded) {
        rows.push('<button type="button" class="pd-diff-gap" data-act="diff-expand-gap" data-gap="' + esc(gapId) + '">' +
          icon('unfold-vertical', 14) + '<span>' + pdT('展开 ') + count + pdT(' 行未改动上下文') + '</span></button>');
        return;
      }
      for (var g = 0; g < count; g++) {
        var nNum = startNew + g, oNum = oldStart + g;
        if (nNum - 1 >= afterLines.length) { break; }
        rows.push('<div class="pd-diff-rowline ctx"><span class="pd-diff-ln">' + (oNum > 0 ? oNum : '') + '</span><span class="pd-diff-ln">' + nNum + '</span><span class="pd-diff-sign"> </span><span class="pd-diff-code">' + esc(afterLines[nNum - 1]) + '</span></div>');
      }
    }

    var lines = diffText ? diffText.replace(/\r\n?/g, '\n').split('\n') : [];
    var hunks = [], curHunk = null;
    lines.forEach(function (l) {
      var hm = /^@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@/.exec(l);
      if (hm) {
        curHunk = {
          header: l,
          aStart: parseInt(hm[1], 10), aCount: hm[2] !== undefined ? parseInt(hm[2], 10) : 1,
          bStart: parseInt(hm[3], 10), bCount: hm[4] !== undefined ? parseInt(hm[4], 10) : 1,
          lines: []
        };
        hunks.push(curHunk);
      } else if (curHunk && (l[0] === '+' || l[0] === '-' || l[0] === ' ' || l === '\\ No newline at end of file')) {
        curHunk.lines.push(l);
      }
    });

    if (!hunks.length) {
      if (afterLines.length) {
        afterLines.forEach(function (lineText, idx) {
          rows.push('<div class="pd-diff-rowline add"><span class="pd-diff-ln"></span><span class="pd-diff-ln">' + (idx + 1) + '</span><span class="pd-diff-sign">+</span><span class="pd-diff-code">' + esc(lineText) + '</span></div>');
        });
      } else {
        lines.forEach(function (l) {
          var cls = /^(\+\+\+|---)/.test(l) ? 'meta' : l[0] === '+' ? 'add' : l[0] === '-' ? 'del' : 'ctx';
          rows.push('<div class="pd-diff-rowline ' + cls + '"><span class="pd-diff-ln"></span><span class="pd-diff-ln"></span><span class="pd-diff-sign">' + esc(l[0] || ' ') + '</span><span class="pd-diff-code">' + esc(cls === 'meta' ? l : l.slice(1)) + '</span></div>');
        });
      }
      return rows.join('') || '<div class="pd-empty">' + esc(pdT('没有文本差异')) + '</div>';
    }

    var cursorNew = 1, cursorOld = 1;
    hunks.forEach(function (h, hi) {
      var gapCount = h.bStart - cursorNew;
      if (gapCount > 0) {
        emitCtxGap('g' + hi, cursorNew, gapCount, cursorOld);
      }
      var oLine = h.aStart, nLine = h.bStart;
      h.lines.forEach(function (l) {
        if (l[0] === '\\') { return; }
        if (l[0] === '+') {
          rows.push('<div class="pd-diff-rowline add"><span class="pd-diff-ln"></span><span class="pd-diff-ln">' + nLine + '</span><span class="pd-diff-sign">+</span><span class="pd-diff-code">' + esc(l.slice(1)) + '</span></div>');
          nLine++;
        } else if (l[0] === '-') {
          rows.push('<div class="pd-diff-rowline del"><span class="pd-diff-ln">' + oLine + '</span><span class="pd-diff-ln"></span><span class="pd-diff-sign">-</span><span class="pd-diff-code">' + esc(l.slice(1)) + '</span></div>');
          oLine++;
        } else {
          rows.push('<div class="pd-diff-rowline ctx"><span class="pd-diff-ln">' + oLine + '</span><span class="pd-diff-ln">' + nLine + '</span><span class="pd-diff-sign"> </span><span class="pd-diff-code">' + esc(l.slice(1)) + '</span></div>');
          oLine++;
          nLine++;
        }
      });
      cursorOld = oLine;
      cursorNew = nLine;
    });
    if (afterLines.length && cursorNew <= afterLines.length) {
      emitCtxGap('tail', cursorNew, afterLines.length - cursorNew + 1, cursorOld);
    }
    return rows.join('');
  }

  function renderReviewPane() {
    var pane = document.getElementById('review-pane');
    if (!pane || !reviewState.open) { return; }
    var sid = reviewState.sid || route().sid || '';
    Array.prototype.forEach.call(pane.querySelectorAll('details[data-insp-fold]'), function (det) {
      reviewState.inspOpen[det.dataset.inspFold] = det.open;
    });
    if (reviewState.paneMode === 'preview') {
      pane.innerHTML = reviewTopBarHtml(sid) + buildBrowserInnerHtml(false);
      applyBrowserFrame(pane, false);
      return;
    }

    if (reviewState.paneMode === 'inspector') {
      pane.innerHTML = reviewTopBarHtml(sid) + '<div class="pd-review-body">' + renderInspectorBody(sid) + '</div>';
      return;
    }
    if (reviewState.paneMode === 'terminal') {
      pane.innerHTML = reviewTopBarHtml(sid) + '<div class="pd-review-body">' + renderReviewTerminalBody(sid) + '</div>';
      return;
    }
    if (reviewState.paneMode === 'files') {
      pane.innerHTML = reviewTopBarHtml(sid) + '<div class="pd-review-body">' + renderReviewFilesBody(sid) + '</div>';
      return;
    }

    var allFiles = currentReviewFiles();
    var q = reviewState.search.trim().toLowerCase();
    var files = q ? allFiles.filter(function (f) { return String(f.path || '').toLowerCase().indexOf(q) >= 0; }) : allFiles;
    var scopeOpts = '<option value="all"' + (reviewState.mode === 'all' ? ' selected' : '') + '>' + esc(pdT('全部改动') + ' (' + reviewState.files.length + ')') + '</option>';
    reviewState.rounds.slice().reverse().forEach(function (rnd) {
      scopeOpts += '<option value="round:' + rnd.seq + '"' + (reviewState.mode === 'round' && reviewState.roundSeq === rnd.seq ? ' selected' : '') + '>' + esc(rnd.label) + '</option>';
    });

    var fileChips = files.map(function (f) {
      var active = f.path === reviewState.activePath;
      var refVal = reviewState.mode === 'round' ? (f.ref || '') : '';
      var stat = f.binary ? pdT('二进制') : ('+' + (f.added || 0) + ' -' + (f.removed || 0));
      return '<button type="button" class="pd-review-chip' + (active ? ' active' : '') + '" data-act="review-file" data-path="' + esc(f.path) + '" data-ref="' + esc(refVal) + '">' +
        '<span class="pd-review-chip-name">' + esc(f.path.split('/').pop() || f.path) + '</span>' +
        '<span class="pd-review-chip-stat">' + esc(stat) + '</span></button>';
    }).join('');

    var detail = reviewState.detail;
    var effectiveTab = reviewState.paneMode === 'preview' && detail && detail.isHtml ? 'preview' : reviewState.viewTab;
    var activeHtml = '';
    if (reviewState.loading || reviewState.detailLoading) {
      activeHtml = '<div class="pd-empty">' + esc(pdT('正在加载…')) + '</div>';
    } else if (reviewState.error) {
      activeHtml = '<div class="pd-empty">' + esc(reviewState.error) + '</div>';
    } else if (!allFiles.length) {
      activeHtml = '<div class="pd-empty">' + esc(pdT('本会话暂无文件改动')) + '</div>';
    } else if (!detail) {
      activeHtml = '<div class="pd-empty">' + esc(pdT('选择上方文件查看改动或预览')) + '</div>';
    } else if (detail.binary) {
      activeHtml = '<div class="pd-empty">' + esc(pdT('二进制文件暂不支持文本对比')) + '</div>';
    } else if (effectiveTab === 'preview' && detail.isHtml) {
      activeHtml = '<div class="pd-html-stage"><iframe class="pd-html-frame" sandbox="allow-scripts" referrerpolicy="no-referrer"></iframe></div>';
    } else if (effectiveTab === 'source') {
      var srcText = String(detail.after || detail.before || '').replace(/\r\n?/g, '\n');
      if (srcText.slice(-1) === '\n') { srcText = srcText.slice(0, -1); }
      var srcRows = srcText ? srcText.split('\n').map(function (ln, i) {
        return '<div class="pd-diff-rowline ctx"><span class="pd-diff-ln">' + (i + 1) + '</span><span class="pd-diff-code">' + esc(ln) + '</span></div>';
      }).join('') : '<div class="pd-empty">' + esc(pdT('文件为空')) + '</div>';
      activeHtml = '<div class="pd-diff-scroll' + (reviewState.wrap ? ' wrap' : '') + '">' + srcRows + '</div>';
    } else {
      activeHtml = '<div class="pd-diff-scroll' + (reviewState.wrap ? ' wrap' : '') + '">' + buildExpandableDiffHtml(detail) + '</div>';
    }

    var tabsHtml = detail ? ('<div class="pd-review-tabs">' +
      '<button type="button" class="pd-review-tab' + (effectiveTab === 'diff' ? ' active' : '') + '" data-act="review-tab" data-tab="diff">' + esc(pdT('差异')) + '</button>' +
      (!detail.binary && (detail.after || detail.before) ? '<button type="button" class="pd-review-tab' + (effectiveTab === 'source' ? ' active' : '') + '" data-act="review-tab" data-tab="source">' + esc(pdT('完整源码')) + '</button>' : '') +
      (detail.isHtml ? '<button type="button" class="pd-review-tab' + (effectiveTab === 'preview' ? ' active' : '') + '" data-act="review-tab" data-tab="preview">' + icon('eye', 13) + '<span>' + esc(pdT('HTML 渲染')) + '</span></button>' : '') +
      '<span style="flex:1"></span>' +
      (effectiveTab === 'diff' && detail && detail.after ? '<button type="button" class="pd-link" data-act="diff-expand-all">' + esc(reviewState.showAll ? pdT('折叠上下文') : pdT('展开全文')) + '</button>' : '') +
      (effectiveTab === 'preview' && detail && detail.isHtml ? '<button type="button" class="pd-icon-btn" data-act="review-fullscreen" title="' + esc(pdT('放大查看')) + '" aria-label="' + esc(pdT('放大查看')) + '">' + icon('maximize-2', 14) + '</button>' : '') +
      '</div>') : '';

    pane.innerHTML = reviewTopBarHtml(sid) +
      '<div class="pd-review-subbar">' +
      '<select id="review-scope" class="pd-review-scope" aria-label="' + esc(pdT('改动范围')) + '">' + scopeOpts + '</select>' +
      '<button type="button" class="pd-icon-btn' + (reviewState.wrap ? ' active' : '') + '" data-act="review-wrap" title="' + esc(pdT('自动换行')) + '" aria-label="' + esc(pdT('自动换行')) + '">' + icon('wrap-text', 15) + '</button>' +
      '</div>' +
      (allFiles.length ? '<div class="pd-review-bar"><div class="pd-search pd-review-search">' + icon('search', 14) + '<input id="review-search" placeholder="' + esc(pdT('筛选文件…')) + '" value="' + esc(reviewState.search) + '"></div><div class="pd-review-chips">' + fileChips + '</div></div>' : '') +
      (detail && detail.path ? '<div class="pd-review-path">' + esc(detail.path) + (detail.truncated ? ' <span class="pd-muted">(' + esc(pdT('文件较大，已截取前 2MB')) + ')</span>' : '') + '</div>' : '') +
      tabsHtml +
      '<div class="pd-review-body">' + activeHtml + '</div>';

    if (detail && detail.isHtml && effectiveTab === 'preview') {
      var rf = pane.querySelector('.pd-html-frame');
      if (rf) {
        var reviewSession = session(sid) || {};
        var reviewBody = { workspaceId: reviewSession.workspaceId || 'computer', path: detail.path || '' };
        if (reviewSession.cwd) { reviewBody.base = reviewSession.cwd; }
        if (detail.status !== 'deleted' && reviewBody.workspaceId && reviewBody.path) {
          // 改动文件用独立站点根端口预览，修复 CSS/JS 根路径依赖；删除的文件没有磁盘内容，退回源码渲染
          api('POST', P + '/api/preview/site', reviewBody).then(function (site) {
            if (!rf || reviewState.detail !== detail || reviewState.paneMode !== 'preview') { return; }
            rf.setAttribute('sandbox', 'allow-scripts allow-same-origin allow-forms allow-popups');
            rf.src = site.url + encodePath(site.entry);
          }).catch(function () {
            rf.setAttribute('sandbox', 'allow-scripts');
            rf.srcdoc = wrapHtmlDoc(detail.after || detail.before || '');
          });
        } else {
          rf.setAttribute('sandbox', 'allow-scripts');
          rf.srcdoc = wrapHtmlDoc(detail.after || detail.before || '');
        }
      }
    }
  }

  /** diffModal：打开右侧审查面板聚焦指定文件改动 */
  function diffModal(sid, ref, path) {
    openReviewPanel(sid, { paneMode: 'diff', path: path || '', ref: ref || '', tab: 'diff', mode: ref ? 'round' : 'all' });
  }

  /** popMenu：在指定位置弹出菜单 */
  function popMenu(x, y, items) {
    closeMenu();
    var m = document.createElement('div');
    m.className = 'pd-menu';
    m.id = 'menu';
    function one(it) {
      var ic = it[3] === 'blank' ? '<span class="pd-menu-blank"></span>' : (it[3] ? icon(it[3], 15) : '');
      return '<button data-menu="' + it[0] + '"' + (it[2] ? ' class="danger"' : '') + '>' + ic + esc(it[1]) + '</button>';
    }
    m.innerHTML = items.map(function (it) {
      if (typeof it === 'string' && it.charAt(0) === '#') { return '<div class="pd-menu-sec">' + esc(it.slice(1)) + '</div>'; }
      if (it === '-') { return '<hr>'; }
      // 带二级菜单：第五项是子菜单的条目，鼠标移上去才展开
      if (it[4]) {
        return '<div class="pd-subwrap"><button type="button" class="pd-subbtn">' + (it[3] ? icon(it[3], 16) : '') + '<span style="flex:1">' + esc(it[1]) + '</span>' + icon('chevron-right', 14) + '</button>' +
          '<div class="pd-menu pd-submenu">' + it[4].map(one).join('') + '</div></div>';
      }
      return one(it);
    }).join('');
    m.addEventListener('mouseover', function (e) {
      var wrap = e.target.closest('.pd-subwrap');
      if (!wrap) { return; }
      var sub = wrap.querySelector('.pd-submenu');
      var wr = wrap.getBoundingClientRect();
      sub.style.maxHeight = (window.innerHeight - 16) + 'px';
      sub.style.display = 'block';
      var sw = sub.offsetWidth, sh = sub.offsetHeight;
      sub.style.display = '';
      var top = Math.max(8, Math.min(wr.top - 4, window.innerHeight - sh - 8));
      sub.style.top = (top - wr.top) + 'px';
      sub.classList.toggle('left', wr.right + sw > window.innerWidth - 8);
    });
    document.body.appendChild(m);
    var w = m.offsetWidth, h = m.offsetHeight;
    m.style.left = Math.min(x, window.innerWidth - w - 8) + 'px';
    m.style.top = Math.min(y, window.innerHeight - h - 8) + 'px';
    return new Promise(function (resolve) { menuResolve = resolve; });
  }
  var menuResolve = null;
  function closeMenu() {
    var m = document.getElementById('menu');
    if (m) { m.remove(); }
    if (menuResolve) { var r = menuResolve; menuResolve = null; r(null); }
  }

  /* ---------- 文件：电脑工作区与手机工作空间 ---------- */
  var ph = { kind: '', ws: '', dev: '', phones: null, path: '', startPath: '', entries: [], root: '', readOnly: false, error: '', loading: false, etag: '', from: '', picked: false };
  var TEXT_EXT = /\.(txt|md|markdown|json|js|ts|jsx|tsx|go|py|dart|java|kt|swift|c|h|cpp|rs|rb|php|sh|yaml|yml|toml|ini|conf|cfg|csv|log|xml|html|css|scss|sql|env)$/i;

  function wsById(id) { return ((host && host.workspaces) || []).filter(function (w) { return w.id === id; })[0]; }
  function fileWorkspaces() { return host ? (host.workspaces || []) : []; }
  function filePeers() { return (localHost && localHost.computers) || []; }
  var peerOnline = {};
  var peerProbing = false, peerProbeAt = 0;

  /** probePeerComputers：探测已配对电脑是否在线，文件列表只保留在线的电脑 */
  function probePeerComputers(force) {
    var peers = filePeers();
    if (peerProbing || (!force && Date.now() - peerProbeAt < 5000)) { return Promise.resolve(); }
    if (!peers.length) { peerOnline = {}; return Promise.resolve(); }
    peerProbing = true;
    peerProbeAt = Date.now();
    return Promise.all(peers.map(function (peer) {
      if (typeof AbortController === 'undefined') {
        return api('GET', '/admin/computers/' + encodeURIComponent(peer.id) + '/api/files/phones').then(function (phones) {
          peerPhones[peer.id] = activePhones(phones);
          return true;
        }).catch(function () { return false; });
      }
      var ctrl = new AbortController();
      var tm = setTimeout(function () { try { ctrl.abort(); } catch (_) {} }, 2500);
      return PdI18n.fetch('/admin/computers/' + encodeURIComponent(peer.id) + '/api/files/phones', { credentials: 'same-origin', signal: ctrl.signal, keepAbort: true }).then(function (res) {
        clearTimeout(tm);
        if (!res.ok) { return false; }
        return res.json().then(function (phones) { peerPhones[peer.id] = activePhones(phones); return true; }).catch(function () { return false; });
      }).catch(function () { clearTimeout(tm); return false; });
    })).then(function (flags) {
      peerProbing = false;
      var changed = false;
      var next = {};
      peers.forEach(function (peer, i) {
        next[peer.id] = !!flags[i];
        if (peerOnline[peer.id] !== next[peer.id]) { changed = true; }
      });
      peerOnline = next;
      if (changed && filesRoute(route())) { fsRedraw(); }
    }, function () { peerProbing = false; });
  }
  function activePhones(devices) {
    return (devices || []).filter(function (d) { return !d.revoked && (d.platform === 'ios' || d.platform === 'android'); });
  }
  function filesRoute(r) { return r.page === 'phone' || r.page === 'discover'; }
  function applyFileRoute(r) {
    if (!r.phone || (ph.kind === 'phone' && ph.dev === r.phone)) { return; }
    Object.assign(ph, { kind: 'phone', dev: r.phone, ws: '', path: '', startPath: '', entries: [], root: '', error: '', from: '', picked: true });
  }
  function updateFilePhones(list) {
    var next = activePhones(list);
    var before = (ph.phones || []).find(function (p) { return p.id === ph.dev; });
    var after = next.find(function (p) { return p.id === ph.dev; });
    var sig = function (items) { return JSON.stringify(items.map(function (p) { return [p.id, p.name, p.online]; })); };
    var changed = !ph.phones || sig(ph.phones) !== sig(next);
    ph.phones = next;
    renderDeviceTrigger();
    if (!changed || !filesRoute(route())) { return; }
    if (!ph.loading && ph.kind === 'phone' && (!before || before.online !== (after && after.online))) {
      if (after && after.online) { fsLoad(); return; }
      ph.error = pdT(after ? '手机不在线，请在手机上打开 PocketDesk' : '找不到这台手机');
      renderMain();
    }
    var listBody = function () { return document.getElementById('list')?.querySelector('.pd-list-body'); };
    var top = listBody()?.scrollTop || 0;
    renderList();
    var body = listBody();
    if (body) { body.scrollTop = top; }
  }
  function openFiles() {
    ph.from = ''; ph.picked = false;
    var curOwner = computerId || '';
    var last = load('pd.fileSource', null);
    if (last && last.kind === 'phone' && last.id && (last.owner || '') === curOwner) {
      var phoneHash = 'phone/' + encodeURIComponent(last.id);
      if (location.hash !== '#' + phoneHash) { location.hash = phoneHash; return; }
      applyFileRoute(route());
      fsLoad();
      return;
    }
    if (location.hash === '#discover') { fsLoad(); } else { location.hash = 'discover'; }
  }
  function wsBase() { return P + '/api/ws/' + encodeURIComponent(ph.ws); }
  function isWsSrc() { return ph.kind === 'ws'; }
  function fsReady() { return !!(isWsSrc() ? ph.ws : ph.dev) && !ph.error; }
  function fsName() {
    if (isWsSrc()) { var w = wsById(ph.ws); return w ? w.name : pdT('工作区'); }
    var phone = (ph.phones || []).find(function (p) { return p.id === ph.dev; });
    return phone ? phone.name : pdT('文件');
  }

  /** fsRows：左侧列表——电脑的工作区与在线的手机、在线的已配对电脑（离线设备不显示） */
  function fsRows() {
    var q = wsQuery.trim().toLowerCase();
    var targetPhone = route().phone || '';
    var allWss = targetPhone ? [] : fileWorkspaces();
    var wss = q ? allWss.filter(function (w) { return (w.name + ' ' + (w.rootPath || '')).toLowerCase().indexOf(q) >= 0; }) : allWss;
    var phones = null;
    if (ph.phones) {
      phones = targetPhone ? ph.phones.filter(function (p) { return p.id === targetPhone; }) : ph.phones.filter(function (p) { return !!p.online; });
      if (q) { phones = phones.filter(function (p) { return (p.name + ' ' + pdT(p.online ? '在线' : '不在线')).toLowerCase().indexOf(q) >= 0; }); }
    }
    var peers = (targetPhone ? [] : filePeers()).filter(function (peer) {
      return peer.id !== computerId && peerOnline[peer.id] === true && (!q || peer.name.toLowerCase().indexOf(q) >= 0);
    });
    if (q && !wss.length && !peers.length && (!phones || !phones.length)) {
      return '<div class="pd-empty">' + pdT('没有找到') + '</div>';
    }
    var out = '';
    if (!q || wss.length) {
      out += '<div class="pd-list-sec">' + esc(host ? host.host.name : pdT(computerId ? '远程电脑' : '本机电脑')) + '</div>';
      out += wss.length ? wss.map(function (w) {
        return '<button class="pd-row' + (isWsSrc() && w.id === ph.ws ? ' active' : '') + '" data-act="fs-pick" data-kind="ws" data-id="' + esc(w.id) + '"><div class="pd-row-avatar">' + avatarHtml('host') + '</div>' +
          '<div class="pd-row-main"><div class="pd-row-line"><span class="pd-row-title">' + esc(w.name) + '</span></div><div class="pd-row-sub">' + esc(w.rootPath) + '</div></div></button>';
      }).join('') : pdH('<div class="pd-empty">还没有工作区</div>');
    }
    if (!q || (phones && phones.length)) {
      out += pdH('<div class="pd-list-sec">手机</div>');
      if (!phones) { return out + pdH('<div class="pd-empty">正在读取…</div>'); }
      var visiblePhones = targetPhone ? phones.filter(function (p) { return p.id === targetPhone; }) : phones;
      out += visiblePhones.length ? visiblePhones.map(function (p) {
        return '<button class="pd-row' + (ph.kind === 'phone' && p.id === ph.dev ? ' active' : '') + '" data-act="fs-pick" data-kind="phone" data-id="' + esc(p.id) + '" data-phone="' + esc(p.id) + '" data-name="' + esc(p.name) + '"><div class="pd-row-avatar">' + avatarHtml('phone') + '</div>' +
          '<div class="pd-row-main"><div class="pd-row-line"><span class="pd-row-title">' + esc(p.name) + '</span></div><div class="pd-row-sub">' + (p.online ? pdT('在线') : pdT('不在线')) + '</div></div></button>';
      }).join('') : pdH(targetPhone ? '<div class="pd-empty">这台手机当前不在线</div>' : '<div class="pd-empty">没有在线的手机<br>在手机上打开 PocketDesk 后会出现在这里</div>');
    }
    if (peers.length) {
      out += '<div class="pd-list-sec">' + esc(pdT('已配对电脑')) + '</div>' + peers.map(function (peer) {
        return '<a class="pd-row pd-device-link" href="' + computerURL(peer.id, 'discover') + '">' +
          '<div class="pd-row-avatar">' + avatarHtml('host') + '</div><div class="pd-row-main"><div class="pd-row-title">' +
          esc(peer.name) + '</div></div>' + icon('chevron-right', 15) + '</a>';
      }).join('');
    }
    return out;
  }

  /** canEditFs：当前位置是否允许重命名、删除 */
  function canEditFs() { return fsReady() && !ph.readOnly; }

  function installedAgentKinds() {
    return ((host && host.agents) || []).filter(function (agent) { return agent.installed; }).map(function (agent) { return agent.kind; });
  }

  function folderAgentPicker(rel, wsId, folderName) {
    var installed = installedAgentKinds();
    if (!installed.length) { toast(pdT('没有可用的 Agent')); return; }
    modal(pdT('用 Agent 提问此文件夹'),
      '<div class="pd-muted" style="margin-bottom:10px">' + esc(folderName || rel || pdT('文件夹')) + '</div><div class="pd-pick-list">' +
      installed.map(function (kind) {
        return '<button class="pd-pick-row" data-act="folder-agent-start" data-kind="' + esc(kind) + '" data-ws="' + esc(wsId) + '" data-path="' + esc(rel || '.') + '" data-name="' + esc(folderName || '') + '">' +
          avatarHtml(kind, true) + '<span class="pd-row-main"><span class="pd-row-title">' + esc(AGENT[kind] || kind) + '</span></span></button>';
      }).join('') + '</div>',
      pdH('<button class="pd-btn" data-act="modal-close">取消</button>'));
  }

  function createFolderAgentSession(kind, wsId, rel, folderName) {
    closeModal();
    api('POST', P + '/api/sessions', {
      kind: kind,
      workspaceId: wsId,
      cwd: rel || '.',
      title: folderName + ' · ' + (AGENT[kind] || kind),
      instruction: '用户正在查看文件夹「' + folderName + '」。请结合这个目录中的文件回答用户问题，必要时先读取相关文件。'
    }).then(function (s2) {
      sessions.push(s2);
      unhideSession(s2.id);
      location.hash = 'chat/' + encodeURIComponent(s2.id);
    }).catch(function (er) { toast(er.message); });
  }

  function fsMain() {
    var ready = fsReady();
    var canEdit = ready && !ph.readOnly;
    var startPath = ph.startPath || '';
    var isWithinStart = !startPath || ph.path === startPath || ph.path.indexOf(startPath + '/') === 0;
    var canFolderUp = !!ph.path && ph.path !== startPath && isWithinStart;
    var backBtn = canFolderUp
      ? pdH('<button class="pd-icon-btn" data-act="fs-cd" data-path="') + esc(fsParent(ph.path)) + pdH('" title="上一级" aria-label="上一级">') + icon('chevron-left', 18) + '</button>'
      : (ph.from === 'chat'
        ? pdH('<button class="pd-icon-btn" data-act="fs-back-chat" title="返回消息" aria-label="返回消息">') + icon('chevron-left', 18) + '</button>'
        : pdH('<button class="pd-icon-btn" data-back="discover" title="返回发现" aria-label="返回发现">') + icon('chevron-left', 18) + '</button>');
    var currentFolderName = ph.path ? ph.path.split('/').pop() : fsName();
    var head = '<header class="pd-head">' + backBtn + '<div class="pd-head-main"><div class="pd-head-title">' + esc(fsName()) + '</div><div class="pd-head-sub pd-mono">' + esc(ph.root || (isWsSrc() ? '' : pdT('管理手机上的工作空间'))) + '</div></div><div class="pd-head-acts">' +
      (!computerId && !isWsSrc() && ph.dev ? '<button class="pd-btn" data-act="fs-root">' + icon('folder-search', 16) + pdH('更换目录</button>') : '') +
      (isWsSrc() && ready ? '<button class="pd-icon-btn" data-act="folder-agent-pick" data-ws="' + esc(ph.ws) + '" data-path="' + esc(ph.path || '.') + '" data-name="' + esc(currentFolderName) + '" title="' + esc(pdT('用 Agent 提问此文件夹')) + '" aria-label="' + esc(pdT('用 Agent 提问此文件夹')) + '">' + icon('message-square-plus', 17) + '</button>' : '') +
      (canEdit ? '<button class="pd-btn" data-act="fs-mkdir">' + icon('folder-plus', 16) + pdH('新建文件夹</button>') +
        '<button class="pd-btn pd-btn-primary" data-act="fs-upload">' + icon('upload', 16) + pdH('上传</button>') : '') +
      pdH('<button class="pd-icon-btn" data-act="fs-refresh" title="刷新" aria-label="刷新">') + icon('refresh-cw', 16) + '</button>' +
      (!computerId && !isWsSrc() && ph.dev ? pdH('<button class="pd-icon-btn" data-act="phone-kick" title="移除这台手机" aria-label="移除这台手机">') + icon('trash', 16) + '</button>' : '') + '</div></header>';
    var body;
    if (!ph.kind && ph.phones) {
      body = '<div class="pd-empty">' + esc(filePeers().length || ph.phones.length ? pdT('请选择要浏览的设备或工作区') : pdT('请先连接其他电脑或手机')) + '</div>';
    }
    else if (!ph.kind) { body = pdH('<div class="pd-empty">正在读取…</div>'); }
    else if (ph.error) { body = '<div class="pd-warn">' + icon('alert-triangle', 16) + '<div>' + esc(ph.error) + '</div></div>'; }
    else {
      var parts = ph.path ? ph.path.split('/') : [];
      var crumbs = '<button class="pd-link" data-act="fs-cd" data-path="">' + (isWsSrc() ? esc(fsName()) : pdT('工作空间')) + '</button>' + parts.map(function (p, i) {
        return '<span>/</span><button class="pd-link" data-act="fs-cd" data-path="' + esc(parts.slice(0, i + 1).join('/')) + '">' + esc(p) + '</button>';
      }).join('');
      var rows = ph.entries.map(function (e) {
        var p = (ph.path ? ph.path + '/' : '') + e.name;
        var tile = e.isDir ? tileHtml('folder', 'var(--pd-tile-blue)') : isImage(e.name) ? tileHtml('image', 'var(--pd-tile-teal)') : tileHtml('file', 'var(--pd-tile-indigo)');
        var pin = pinnedFile(ph.ws, p);
        return '<tr class="pd-fsrow" data-path="' + esc(p) + '" data-name="' + esc(e.name) + '" data-dir="' + (e.isDir ? 1 : 0) + '"><td><button class="pd-name pd-name-btn" data-act="fs-open" data-path="' + esc(p) + '" data-dir="' + (e.isDir ? 1 : 0) + '">' + tile + '<span>' + esc(e.name) + '</span></button></td>' +
          '<td class="pd-muted pd-nowrap pd-hide-s">' + (e.isDir ? '' : fmtSize(e.size)) + '</td><td class="pd-muted pd-nowrap pd-hide-s">' + (e.modTime ? fmtTime(e.modTime).slice(0, 16) : '') + '</td><td class="pd-file-row-end">' +
          (e.isDir && isWsSrc() ? '<button class="pd-icon-btn" data-act="folder-agent-pick" data-ws="' + esc(ph.ws) + '" data-path="' + esc(p) + '" data-name="' + esc(e.name) + '" title="' + esc(pdT('用 Agent 提问此文件夹')) + '" aria-label="' + esc(pdT('用 Agent 提问此文件夹')) + '">' + icon('message-square-plus', 16) + '</button>' +
            '<button class="pd-icon-btn" data-act="doc-file-pin" data-dir="1" data-ws="' + esc(ph.ws) + '" data-path="' + esc(p) + '" title="' + esc(pdT(pin ? '取消置顶' : '置顶文件')) + '" aria-label="' + esc(pdT(pin ? '取消置顶' : '置顶文件')) + '">' + icon(pin ? 'pin-off' : 'pin', 16) + '</button>' : '') + '</td>' +
          '</tr>';
      }).join('');
      body = '<div class="pd-crumbs">' + crumbs + (ph.loading ? pdH('<em class="pd-muted" style="margin-left:8px;font-style:normal">加载中…</em>') : '') + '</div>' +
        '<div class="pd-card' + (canEdit ? ' pd-drop' : '') + '">' + (rows ? pdH('<table class="pd-table"><tr><th>名称</th><th class="pd-hide-s" style="width:90px">大小</th><th class="pd-hide-s" style="width:140px">修改时间</th><th class="pd-file-row-end"></th></tr>') + rows + '</table>' :
          '<div class="pd-empty">' + (canEdit ? pdT('这个文件夹是空的，把文件拖进来即可上传') : pdT('这个文件夹是空的')) + '</div>') + '</div>';
    }
    return head + '<div class="pd-page"><div class="pd-page-inner" style="max-width:none">' + body + '</div></div><input type="file" id="fs-file" class="pd-file-input" multiple tabindex="-1" aria-hidden="true">';
  }

  function phonesBase() { return computerId ? P + '/api/files/phones' : '/admin/api/phones'; }
  function phoneBase() { return (computerId ? phonesBase() + '/' : '/admin/api/phone/') + encodeURIComponent(ph.dev); }
  function phoneCall(op, args) { return api('POST', phoneBase() + '/call', { op: op, args: args || {} }); }
  function phoneFileUrl(p) { return phoneBase() + '/file?path=' + encodeURIComponent(p); }
  function fsUrl(p) { return isWsSrc() ? wsBase() + '/file?path=' + encodeURIComponent(p) : phoneFileUrl(p); }
  function fsParent(p) { var i = p.lastIndexOf('/'); return i < 0 ? '' : p.slice(0, i); }
  function fsRedraw() { if (route().page === 'phone' || route().page === 'discover') { renderList(); renderMain(); } }

  /**
   * fsLoad：刷新左侧列表并读取当前目录
   *
   * 处理流程：
   * 1、读取在线的手机；当前位置失效（工作区被删、手机下线）或还没选时，改选第一个电脑工作区，没有则选第一台手机
   * 2、读取当前目录
   */
  var fsGeneration = 0;
  function fsLoad() {
    var generation = ++fsGeneration;
    ph.loading = true;
    fsRedraw();
    return (host ? Promise.resolve() : loadHost()).then(function () {
      return api('GET', phonesBase()).catch(function (er) {
        if (route().phone) { throw er; }
        return [];
      });
    }).then(function (list) {
      if (generation !== fsGeneration) { return; }
      // 1、位置
      updateFilePhones(list);
      probePeerComputers(false);
      if (route().phone && !ph.phones.some(function (p) { return p.id === ph.dev; })) {
        ph.error = pdT('找不到这台手机');
        return;
      }
      var wss = fileWorkspaces();
      var ok = ph.kind === 'phone' ? ph.phones.some(function (p) { return p.id === ph.dev; }) : (ph.kind === 'ws' && wss.some(function (w) { return w.id === ph.ws; }));
      if (!ok) {
        ph.path = '';
        ph.entries = [];
        // 用户明确选了手机（或地址栏指定了手机）时不自动改回电脑，只提示手机不在线
        if (ph.kind === 'phone' && (ph.picked || route().phone)) {
          ph.error = pdT('手机不在线，请在手机上打开 PocketDesk');
          return;
        }
        if (wss.length) {
          var initial = wss.find(function (w) { return w.isDefault; }) || wss.find(function (w) { return w.id !== 'computer'; }) || wss[0];
          ph.kind = 'ws'; ph.ws = initial.id; ph.dev = ''; ph.path = initial.home || ''; ph.startPath = (computerId && initial.id !== 'computer') ? ph.path : '';
        }
        else if (ph.phones.some(function (p) { return p.online; })) {
          ph.kind = 'phone'; ph.dev = ph.phones.find(function (p) { return p.online; }).id; ph.ws = '';
        }
        else { ph.kind = ''; ph.ws = ''; ph.dev = ''; ph.root = ''; ph.error = ''; return; }
      }
      // 2、目录
      if (isWsSrc()) {
        return api('GET', wsBase() + '/list?path=' + encodeURIComponent(ph.path || '.')).then(function (r) {
          if (generation !== fsGeneration) { return; }
          ph.entries = r.entries || [];
          ph.readOnly = !!r.readOnly || !!(computerId && !host.config.features.fileEdit);
          ph.root = wsById(ph.ws).rootPath;
          ph.error = '';
        });
      }
      return phoneCall('list', { path: ph.path }).then(function (r) {
        if (generation !== fsGeneration) { return; }
        ph.entries = r.entries || [];
        ph.readOnly = false;
        ph.root = r.root || '';
        ph.error = '';
      });
    }).catch(function (er) { if (generation === fsGeneration) { ph.error = errText(er, pdT('读取失败')); } }).then(function () {
      if (generation === fsGeneration) { ph.loading = false; fsRedraw(); }
    });
  }

  /** fsOp：新建文件夹、重命名、删除 */
  function fsOp(op, p, name) {
    if (isWsSrc()) { return api('POST', wsBase() + '/ops', { op: op, path: op === 'mkdir' ? (ph.path || '.') : p, name: name }); }
    if (op === 'delete') { return phoneCall('delete', { paths: [p] }); }
    return phoneCall(op, { path: op === 'mkdir' ? ph.path : p, name: name });
  }

  /** uniqueName：与目录里已有的名字重复时加序号 */
  function uniqueName(name, taken) {
    if (!taken[name]) { return name; }
    var i = name.lastIndexOf('.');
    var stem = i > 0 ? name.slice(0, i) : name, ext = i > 0 ? name.slice(i) : '';
    var n = 1;
    while (taken[stem + ' (' + n + ')' + ext]) { n++; }
    return stem + ' (' + n + ')' + ext;
  }

  function fsUpload(files) {
    if (!files.length || !fsReady() || ph.readOnly) { return; }
    if (!isWsSrc()) { phoneUpload(files); return; }
    var taken = {}, dir = ph.path, id = ph.ws;
    ph.entries.forEach(function (e) { taken[e.name] = true; });
    toast(pdT('正在上传 ') + files.length + pdT(' 个文件…'));
    files.reduce(function (chain, f) {
      return chain.then(function () {
        var name = uniqueName(f.name, taken);
        taken[name] = true;
        var url = P + '/api/ws/' + encodeURIComponent(id) + '/file?create=1&path=' + encodeURIComponent((dir ? dir + '/' : '') + name);
        return PdI18n.fetch(url, { method: 'PUT', body: f, credentials: 'same-origin' }).then(function (res) {
          if (res.ok) { return; }
          return res.json().catch(function () { return null; }).then(function (d) { throw new Error(PdI18n.error(d && d.message) || pdT('上传失败')); });
        });
      });
    }, Promise.resolve()).then(function () { toast(pdT('已上传')); fsLoad(); }).catch(function (er) { toast(er.message); fsLoad(); });
  }

  function phoneUpload(files) {
    if (!files.length || !ph.dev) { return; }
    toast(pdT('正在上传 ') + files.length + pdT(' 个文件到手机…'));
    uploadForm(phoneBase() + '/upload?dir=' + encodeURIComponent(ph.path), files)
      .then(function () { toast(pdT('已上传到手机')); fsLoad(); }).catch(function (er) { toast(er.message); });
  }

  function workspaceFileActions(ws, file) {
    return '<button class="pd-btn" data-act="doc-file-pin" data-ws="' + esc(ws) + '" data-path="' + esc(file) + '">' +
      pinLabel(ws, file) + '</button><button class="pd-btn" data-go="' + esc(documentURL(ws, file) + '?ask') + '">' +
      icon('messages-square', 16) + pdH('问文档</button>');
  }

  /** fsOpen：图片预览，文本在窗口里编辑，其他格式用默认程序打开（手机上的先存到电脑） */
  function fsOpen(p) {
    var name = p.split('/').pop();
    if (isImage(name)) {
      imagePreview(name, fsUrl(p), isWsSrc() ? workspaceFileActions(ph.ws, p) +
        '<button class="pd-btn" data-act="' + (computerId ? 'fs-download' : 'fs-reveal') + '" data-path="' + esc(p) + '">' +
        icon(computerId ? 'download' : 'folder-open', 16) + esc(pdT(computerId ? '下载' : '显示')) + '</button>'
        : '<button class="pd-btn" data-act="phone-fetch" data-path="' + esc(p) + '">' + icon('download', 16) + pdH('存到电脑</button>'));
      return;
    }
    if (/\.(html?|svg)$/i.test(name)) {
      // HTML / SVG 与其它文档共用同一个阅读页面，只是正文用实时渲染方式展示
      var webWs = isWsSrc() ? ph.ws : ('@phone:' + (ph.dev || ''));
      location.hash = documentPageURL(webWs, p);
      return;
    }
    if (isWsSrc() && (TEXT_EXT.test(name) || /\.(pdf|docx|xlsx|pptx|epub)$/i.test(name))) {
      location.hash = documentURL(ph.ws, p);
      return;
    }
    if (!TEXT_EXT.test(name)) {
      if (isWsSrc()) {
        if (computerId) { downloadWorkspaceFile(p); return; }
        api('POST', '/admin/api/open', { which: 'wsfile', id: ph.ws, path: p }).catch(function (er) { toast(er.message); });
        return;
      }
      if (computerId) { downloadWorkspaceFile(p); return; }
      toast(pdT('正在从手机取文件…'));
      api('POST', '/admin/api/phone/' + encodeURIComponent(ph.dev) + '/fetch', { path: p, open: true }).catch(function (er) { toast(er.message); });
      return;
    }
    editTextFile(p);
  }

  function downloadWorkspaceFile(path) {
    var link = document.createElement('a');
    link.href = fsUrl(path) + (isWsSrc() ? '&download=1' : '&dl=1');
    link.download = documentName(path);
    document.body.appendChild(link);
    link.click();
    link.remove();
  }

  function remoteFolderPicker(onPick) {
    function browse(space, path) {
      modal(pdT('选择工作目录'),
        '<div class="pd-muted" id="remote-folder-path"></div><div class="pd-pick-list" id="remote-folders"></div>',
        pdH('<button class="pd-btn" data-act="modal-close">取消</button><button class="pd-btn pd-btn-primary" id="remote-folder-pick">使用这个文件夹</button>'));
      var list = document.getElementById('remote-folders');
      var pick = document.getElementById('remote-folder-pick');
      pick.disabled = true;
      function row(name, iconName, action) {
        var button = document.createElement('button');
        button.className = 'pd-pick-row';
        button.innerHTML = icon(iconName, 16) + '<span>' + esc(name) + '</span>';
        button.onclick = action;
        list.appendChild(button);
      }
      if (!space) {
        (host.workspaces || []).forEach(function (w) { row(w.name, 'folder', function () { browse(w, w.home || ''); }); });
        return;
      }
      document.getElementById('remote-folder-path').textContent = space.name + (path ? ' / ' + path : '');
      row(pdT('上一级'), 'chevron-left', function () { if (path) { browse(space, fsParent(path)); } else { browse(null, ''); } });
      api('GET', documentBase(space.id) + '/list?path=' + encodeURIComponent(path || '.')).then(function (result) {
        if (!list.isConnected) { return; }
        pick.disabled = false;
        (result.entries || []).filter(function (entry) { return entry.isDir; }).forEach(function (entry) {
          row(entry.name, 'folder', function () { browse(space, entry.path); });
        });
      }).catch(function (e) { toast(e.message); });
      pick.onclick = function () {
        closeModal();
        onPick({ ws: space.id, cwd: path || '.', path: space.rootPath + (path ? '/' + path : ''), name: path ? documentName(path) : space.name });
      };
    }
    browse(null, '');
  }

  function editTextFile(p, workspaceID) {
    var name = documentName(p);
    var raw = workspaceID ? documentBase(workspaceID) + '/file' + documentQuery(p) : fsUrl(p);
    var readOnly = workspaceID ? ((wsById(workspaceID) || {}).readOnly || (host && !host.config.features.fileEdit)) : ph.readOnly;
    PdI18n.fetch(raw, { credentials: 'same-origin' }).then(function (res) {
      if (!res.ok) { return res.json().catch(function () { return null; }).then(function (d) { throw new Error(PdI18n.error(d && d.message) || pdT('读取失败')); }); }
      ph.etag = res.headers.get('ETag') || '';
      return res.text();
    }).then(function (text) {
      modalRoot.innerHTML = '<div class="pd-scrim"><div class="pd-dialog pd-editor" role="dialog" aria-modal="true" aria-label="' + esc(name) + '">' +
        '<div class="pd-dialog-head"><div class="pd-dialog-title">' + esc(name) + pdH('</div><button class="pd-icon-btn" data-act="modal-close" aria-label="关闭">') + icon('x', 18) + '</button></div>' +
        '<textarea id="edit-text" class="pd-input" spellcheck="false"' + (readOnly ? ' readonly' : '') + '></textarea>' +
        '<div class="pd-dialog-foot">' + '<button class="pd-btn" data-act="modal-close">' + (readOnly ? pdT('关闭') : pdT('取消')) + '</button>' +
        (readOnly ? '' : '<button class="pd-btn pd-btn-primary" data-act="fs-save" data-ws="' + esc(workspaceID || '') + '" data-path="' + esc(p) + '">' + icon('save', 16) + pdH('保存</button>')) + '</div></div></div>';
      var ta = document.getElementById('edit-text');
      ta.value = text;
      ta.focus();
    }).catch(function (er) { toast(er.message); });
  }

  /** fsSave：保存编辑的文本；电脑上的文件带上打开时的版本，被别处改过会提示冲突 */
  function fsSave(p, workspaceID) {
    var text = document.getElementById('edit-text').value;
    var done = function () { closeModal(); toast(pdT('已保存')); if (workspaceID && documentView) renderDocumentPreview(documentView); else fsLoad(); };
    if (workspaceID || isWsSrc()) {
      PdI18n.fetch((workspaceID ? documentBase(workspaceID) : wsBase()) + '/file?path=' + encodeURIComponent(p), { method: 'PUT', headers: { 'If-Match': ph.etag || '*' }, body: text, credentials: 'same-origin' }).then(function (res) {
        if (res.ok) { done(); return; }
        return res.json().catch(function () { return null; }).then(function (d) { throw new Error(PdI18n.error(d && d.message) || pdT('保存失败')); });
      }).catch(function (er) { toast(errText(er, pdT('保存失败'))); });
      return;
    }
    var f = new File([text], p.split('/').pop(), { type: 'text/plain' });
    uploadForm(phoneBase() + '/upload?overwrite=1&dir=' + encodeURIComponent(fsParent(p)), [f]).then(done).catch(function (er) { toast(er.message); });
  }

  /** phoneRootPicker：浏览手机存储选择工作空间目录 */
  function phoneRootPicker(p) {
    phoneCall('browse', { path: p || '' }).then(function (r) {
      var dirs = (r.dirs || []).map(function (d) {
        return '<button class="pd-pick-row" data-act="phone-browse" data-path="' + esc(r.path + '/' + d) + '">' + icon('folder', 16) + '<span>' + esc(d) + '</span></button>';
      }).join('') || pdH('<div class="pd-empty">没有子文件夹</div>');
      modal(pdT('选择手机工作空间'),
        '<div class="pd-mono pd-muted" style="font-size:0.75rem;word-break:break-all">' + esc(r.path) + '</div>' +
        (r.parent ? '<button class="pd-pick-row" data-act="phone-browse" data-path="' + esc(r.parent) + '">' + icon('chevron-left', 16) + pdH('<span>上一级</span></button>') : '') +
        '<div class="pd-pick-list">' + dirs + '</div>',
        pdH('<button class="pd-btn" data-act="modal-close">取消</button><button class="pd-btn pd-btn-primary" data-act="phone-setroot" data-path="') + esc(r.path) + pdH('">使用这个文件夹</button>'));
    }).catch(function (er) { toast(er.message); });
  }

  /* ---------- 设置 ---------- */

  function settingsMain(section) {
    var name = (SETTINGS.filter(function (s) { return s[0] === section; })[0] || SETTINGS[0])[1];
    var body = host ? ({ overview: overviewView, workspaces: workspacesView, devices: devicesView, transfer: transferView, security: securityView, appearance: appearanceView, documentAI: documentAIView, annotation: annotationSettingsView, about: aboutView }[section] || overviewView)() : ['', ''];
    return '<header class="pd-head">' + phoneBackHtml('@back') + '<div class="pd-head-main"><div class="pd-head-title">' + name + '</div></div>' + (body[1] ? '<div class="pd-head-acts">' + body[1] + '</div>' : '') + '</header>' +
      '<div class="pd-page" data-settings-section="' + esc(section) + '"' + (host ? '' : ' data-settings-loading') + '><div class="pd-page-inner">' + (host ? body[0] : pdH('<div class="pd-empty">正在读取…</div>')) + '</div></div>';
  }

  function refreshSettings(section) {
    var main = document.getElementById('main');
    var page = main && main.querySelector('[data-settings-section]');
    if (!page || page.dataset.settingsSection !== section) { return; }
    if (page.hasAttribute('data-settings-loading')) { renderMain(); return; }
    if (section !== 'overview' && section !== 'devices' && section !== 'security') { return; }
    if (Date.now() < settingsScrollUntil) {
      clearTimeout(settingsRefreshTimer);
      settingsRefreshTimer = setTimeout(function () { if (route().page === 'settings') { refreshSettings(section); } }, 180);
      return;
    }
    var next = document.createElement('template');
    next.innerHTML = settingsMain(section);
    var top = page.scrollTop, changed = false;
    next.content.querySelectorAll('[data-settings-live]').forEach(function (block) {
      var key = block.dataset.settingsLive;
      var current = main.querySelector('[data-settings-live="' + key + '"]');
      if (!current || current.isEqualNode(block)) { return; }
      if (current.contains(document.activeElement)) { return; }
      if (key === 'devices') {
        var rows = Array.from(current.querySelectorAll('[data-device-row]'));
        var incoming = Array.from(block.querySelectorAll('[data-device-row]'));
        if (rows.length && rows.length === incoming.length && rows.every(function (row, i) { return row.dataset.deviceRow === incoming[i].dataset.deviceRow; })) {
          rows.forEach(function (row, i) {
            for (var j = 0; j < row.cells.length; j++) {
              if (!row.cells[j].isEqualNode(incoming[i].cells[j])) { row.cells[j].replaceWith(incoming[i].cells[j]); }
            }
          });
          changed = true;
          return;
        }
      }
      current.replaceWith(block);
      changed = true;
    });
    if (section === 'devices') {
      var head = main.querySelector('.pd-head-acts');
      var remove = head && head.querySelector('[data-act="dev-remove-offline"]');
      var showRemove = next.content.querySelector('[data-act="dev-remove-offline"]');
      if (remove && !showRemove) { remove.remove(); }
      else if (head && !remove && showRemove) { head.prepend(showRemove); }
    }
    if (changed) {
      requestAnimationFrame(function () { if (page.isConnected) { page.scrollTop = top; } });
    }
  }

  var documentImport = null;
  var documentFormats = [['chat_completions', 'Chat Completions'], ['responses', 'Responses'], ['messages', 'Anthropic Messages']];

  /* ---------- AI 增强阅读设置 ---------- */
  var annoDraft = null;

  function defaultAnnoModes() {
    return [
      { id: 'terms', name: pdT('专有名词精解'), builtIn: true, prompt: pdT('聚焦陌生专有名词、技术缩写、核心术语、协议、寄存器、函数名与关键概念；不要对章节标题或整段大意做空泛总结。每个锚点只取文档中精确出现的名词或短词本体（2～24字），围绕它优先问「是什么？」，再结合「为什么？」「怎么工作？」「在本文/本实验里有什么用？」组合成 1～3 个连贯问题（可含多个问号，不要拆成多个词条）。作答尽量用无序列表「- **关键词**：内容」，内容涉及多个方面时可用「##### **小标题**」分成多组无序列表（不必限制在单个列表内），讲清概念、原理、作用或易错点。') },
      { id: 'deep', name: pdT('重难点深挖'), builtIn: true, prompt: pdT('聚焦文档中最容易混淆的底层原理、隐含前置知识、状态流转、时序约束、边界条件与常见工程误区，跳过显而易见的常识性描述。每个锚点精准落在关键机制、重要参数、协议字段、关键函数或核心断言上，围绕「为什么这样设计？」「如果不这样处理会怎样？」「和相近机制有什么本质区别？」提 1～3 个有深度的连贯问题。作答尽量用无序列表「- **关键词**：内容」，内容较多时可用「##### **小标题**」（如「##### **核心机制**」「##### **易错点**」）分成多组列表，把因果关系与避坑点讲透。') },
      { id: 'interview', name: pdT('面试考纲提炼'), builtIn: true, prompt: pdT('围绕技术面试高频考点、核心概念辨析、关键参数阈值、性能复杂度与架构取舍进行深度提炼；避免脱离正文泛泛背八股文。锚点定位高频必考术语、核心组件、关键算法或系统指标上，提问紧扣「底层怎么实现？」「适用什么场景？」「和同类方案对比优缺点是什么？」等 1～3 个面试追问。作答尽量用无序列表「- **关键词**：内容」，按考点维度可用「##### **小标题**」（如「##### **实现原理**」「##### **方案对比**」「##### **高频追问**」）分成多组列表，直击得分要点。') },
      { id: 'beginner', name: pdT('通俗入门拆解'), builtIn: true, prompt: pdT('面向零基础或跨领域读者，扫清晦涩概念、公式与工程黑话带来的阅读门槛；把抽象术语转成日常大白话与生活化类比，严禁再用更生僻的术语去解释术语。锚点优先选最让人卡壳的缩写词、行话或核心步骤名，围绕「用人话讲这是啥？」「就像生活里的什么？」「在这里具体干嘛用的？」提 1～3 个接地气的问题。作答尽量用无序列表「- **关键词**：内容」，可按需要用「##### **小标题**」分成多组列表（如「##### **一句话人话**」「##### **生活类比**」「##### **实际作用**」），让人一眼看懂。') }
    ];
  }

  function annotationFromHost() {
    var ai = host && host.config && host.config.documentAI;
    var a = (ai && ai.annotation) || {};
    var modes = Array.isArray(a.modes) && a.modes.length ? a.modes.map(function (m, i) {
      return { id: String(m.id || ('m' + i)), name: String(m.name || ''), prompt: String(m.prompt || ''), builtIn: !!m.builtIn };
    }) : defaultAnnoModes();
    var density = (a.density === 'low' || a.density === 'medium' || a.density === 'high') ? a.density : 'high';
    var active = a.activeModeId && modes.some(function (m) { return m.id === a.activeModeId; }) ? a.activeModeId : modes[0].id;
    return {
      autoOnFirstOpen: !!a.autoOnFirstOpen,
      explainOnDoubleTap: a.explainOnDoubleTap !== false,
      density: density,
      activeModeId: active,
      modes: modes
    };
  }

  function annoDraftFromDom() {
    if (!annoDraft) { annoDraft = annotationFromHost(); }
    var auto = document.getElementById('anno-auto');
    if (auto) { annoDraft.autoOnFirstOpen = !!auto.checked; }
    var dbl = document.getElementById('anno-dbl');
    if (dbl) { annoDraft.explainOnDoubleTap = !!dbl.checked; }
    var sel = document.getElementById('anno-mode');
    var ta = document.getElementById('anno-mode-prompt');
    if (sel) { annoDraft.activeModeId = sel.value; }
    if (ta) {
      var curId = annoDraft.activeModeId;
      annoDraft.modes = annoDraft.modes.map(function (m) { return m.id === curId ? { id: m.id, name: m.name, prompt: ta.value.trim(), builtIn: !!m.builtIn } : m; });
    }
    if (!annoDraft.modes.length) { annoDraft.modes = defaultAnnoModes(); }
    if (!annoDraft.modes.some(function (m) { return m.id === annoDraft.activeModeId; })) { annoDraft.activeModeId = annoDraft.modes[0].id; }
    return annoDraft;
  }

  /** annotationSettingsView：独立的 AI 增强阅读设置页面 */
  function annotationSettingsView() {
    if (!annoDraft) { annoDraft = annotationFromHost(); }
    return [annoSettingsHtml(), ''];
  }

  function annoSettingsHtml() {
    var cfg = annoDraft || (annoDraft = annotationFromHost());
    var activeMode = cfg.modes.filter(function (m) { return m.id === cfg.activeModeId; })[0] || cfg.modes[0] || { id: '', name: '', prompt: '' };
    var densityOptions = [['low', pdT('精简'), pdT('约 6–10 条，只标最关键的陌生名词')], ['medium', pdT('适中'), pdT('约 10–18 条，兼顾重点与覆盖')], ['high', pdT('密集'), pdT('约 18–30 条，尽量覆盖专有名词与术语')]];
    var modeOptions = cfg.modes.map(function (m) {
      return '<option value="' + esc(m.id) + '"' + (m.id === cfg.activeModeId ? ' selected' : '') + '>' + esc(m.name) + (m.builtIn ? '' : pdT('（自定义）')) + '</option>';
    }).join('');
    var densityHtml = densityOptions.map(function (x) {
      var on = cfg.density === x[0];
      return '<button type="button" class="pd-anno-density-opt' + (on ? ' active' : '') + '" data-act="anno-density" data-density="' + x[0] + '" aria-pressed="' + (on ? 'true' : 'false') + '">' +
        '<span class="pd-anno-density-name">' + esc(x[1]) + '</span><span class="pd-anno-density-desc">' + esc(x[2]) + '</span></button>';
    }).join('');
    return '<div id="anno-settings" class="pd-anno-page">' +
      '<div class="pd-card pd-ai-hero"><div class="pd-ai-hero-icon">' + icon('book-marked', 20) + '</div>' +
      '<div class="pd-ai-hero-info"><div class="pd-ai-hero-title">' + esc(pdT('AI 增强阅读')) + '</div>' +
      '<div class="pd-setting-desc">' + esc(pdT('在文档正文的陌生专有名词旁显示光点，点开即可查看简短解读与可能追问。')) + '</div></div></div>' +
      '<div class="pd-h2">' + esc(pdT('自动生成')) + '</div>' +
      '<div class="pd-card">' +
      '<div class="pd-setting"><div class="pd-setting-text"><div>' + esc(pdT('首次阅读自动生成')) + '</div><div class="pd-setting-desc">' + esc(pdT('第一次打开这篇文档时自动提取术语级的 AI 增强阅读词条')) + '</div></div>' + toggle('anno-auto', cfg.autoOnFirstOpen) + '</div>' +
      '<div class="pd-setting"><div class="pd-setting-text"><div>' + esc(pdT('双击正文定点解读')) + '</div><div class="pd-setting-desc">' + esc(pdT('在文档正文任意位置双击，对这一段的难点生成定点解读')) + '</div></div>' + toggle('anno-dbl', cfg.explainOnDoubleTap) + '</div>' +
      '</div>' +
      '<div class="pd-h2">' + esc(pdT('侧重模式')) + '</div>' +
      '<div class="pd-card pd-ai-card">' +
      '<div class="pd-field"><label for="anno-mode">' + esc(pdT('当前侧重模式')) + '</label>' +
      '<select class="pd-input" id="anno-mode">' + modeOptions + '</select>' +
      '<div class="pd-setting-desc">' + esc(pdT('侧重模式决定挖掘哪些词条、从什么角度讲解。')) + '</div></div>' +
      '<div class="pd-field"><div class="pd-field-label-row"><label for="anno-mode-prompt">' + esc(pdT('提示词')) + '</label>' +
      '<div class="pd-ai-preset-acts"><button type="button" class="pd-link" data-act="anno-mode-reset">' + icon('rotate-ccw', 14) + esc(pdT('重置提示词')) + '</button>' +
      '<button type="button" class="pd-link" data-act="anno-mode-new">' + icon('plus', 14) + esc(pdT('新增侧重模式')) + '</button>' +
      (!activeMode.builtIn && activeMode.id ? '<button type="button" class="pd-link pd-link-danger" data-act="anno-mode-del">' + esc(pdT('删除当前模式')) + '</button>' : '') + '</div></div>' +
      '<textarea id="anno-mode-prompt" class="pd-input" style="height:170px;padding:10px 12px;resize:vertical" maxlength="2000" placeholder="' + esc(pdT('描述要侧重挖掘哪些词条、从什么角度讲解')) + '">' + esc(activeMode.prompt || '') + '</textarea>' +
      '<div class="pd-setting-desc">' + esc(pdT('切换上方模式时这里会显示对应提示词，可以直接修改后保存。')) + '</div></div>' +
      '</div>' +
      '<div class="pd-h2">' + esc(pdT('批注密度')) + '</div>' +
      '<div class="pd-card pd-ai-card"><div class="pd-anno-density" id="anno-density">' + densityHtml + '</div>' +
      '<div class="pd-setting-desc">' + esc(pdT('密度决定每次提取的词条数量上限；密集会覆盖更多陌生专有名词、缩写与术语。')) + '</div></div>' +
      '<div class="pd-savebar" style="margin-top:18px"><button class="pd-btn pd-btn-primary" data-act="anno-save">' + icon('save', 15) + esc(pdT('保存 AI 增强阅读设置')) + '</button></div>' +
      '</div>';
  }

  function refreshAnnoSettings() {
    var box = document.getElementById('anno-settings');
    if (!box) { return; }
    var tmp = document.createElement('div');
    tmp.innerHTML = annoSettingsHtml();
    if (tmp.firstElementChild) { box.replaceWith(tmp.firstElementChild); }
  }

  function openAnnoModeEditor() {
    modal(pdT('新增侧重模式'),
      '<div class="pd-field"><label for="anno-mode-name">' + esc(pdT('模式名称')) + '</label>' +
      '<input id="anno-mode-name" class="pd-input" maxlength="60" placeholder="' + esc(pdT('如：专有名词精解、重难点深挖')) + '"></div>' +
      '<div class="pd-field"><label for="anno-mode-prompt">' + esc(pdT('提示词')) + '</label>' +
      '<textarea id="anno-mode-prompt" class="pd-input" style="height:150px;padding:8px 10px;resize:vertical" maxlength="2000" placeholder="' + esc(pdT('描述要侧重挖掘哪些词条、从什么角度讲解')) + '"></textarea></div>',
      '<button class="pd-btn" data-act="modal-close">' + esc(pdT('取消')) + '</button>' +
      '<button class="pd-btn pd-btn-primary" id="anno-mode-commit">' + esc(pdT('保存')) + '</button>');
    document.getElementById('anno-mode-commit').onclick = function () {
      var cfg = annoDraftFromDom();
      var name = document.getElementById('anno-mode-name').value.trim();
      var prompt = document.getElementById('anno-mode-prompt').value.trim();
      if (!name || !prompt) { toast(pdT('名称和提示词不能为空')); return; }
      var newId = 'am-' + Date.now();
      cfg.modes.push({ id: newId, name: name, prompt: prompt, builtIn: false });
      cfg.activeModeId = newId;
      closeModal();
      refreshAnnoSettings();
    };
  }

  function saveAnnotationSettings(btn) {
    var cfg = annoDraftFromDom();
    if (!cfg.modes.some(function (m) { return m.id === cfg.activeModeId && m.prompt; })) {
      toast(pdT('当前侧重模式的提示词不能为空'));
      return;
    }
    var body = {
      autoOnFirstOpen: !!cfg.autoOnFirstOpen,
      explainOnDoubleTap: !!cfg.explainOnDoubleTap,
      density: cfg.density,
      activeModeId: cfg.activeModeId,
      modes: cfg.modes.map(function (m) { return { id: m.id, name: m.name, prompt: m.prompt, builtIn: !!m.builtIn }; })
    };
    btn.disabled = true;
    api('PUT', P + '/api/document-ai/annotation', body).then(function (res) {
      if (host && host.config) {
        host.config.documentAI = host.config.documentAI || {};
        host.config.documentAI.annotation = res.annotation || body;
      }
      annoDraft = null;
      refreshAnnoSettings();
      if (window.PDDocAssist && PDDocAssist.markConfigChanged) { PDDocAssist.markConfigChanged(); }
      toast(pdT('已保存 AI 增强阅读设置'));
    }).catch(function (er) { toast((er && er.message) || pdT('保存失败')); }).finally(function () { btn.disabled = false; });
  }

  function openDocPresetEditor(preset, initialPrompt, onDone) {
    var editing = !!preset;
    modal(editing ? pdT('编辑系统提示词预设') : pdT('新建系统提示词预设'),
      '<div class="pd-field"><label for="doc-preset-name">' + esc(pdT('预设名称')) + '</label>' +
      '<input id="doc-preset-name" class="pd-input" maxlength="100" placeholder="' + esc(pdT('如：费曼学习、知识扩展')) + '" value="' + esc(preset ? preset.name : '') + '"></div>' +
      '<div class="pd-field"><label for="doc-preset-body">' + esc(pdT('系统提示词')) + '</label>' +
      '<textarea id="doc-preset-body" class="pd-input" style="height:150px;padding:8px 10px;resize:vertical" maxlength="8000" placeholder="' + esc(pdT('你是一名……')) + '">' + esc(preset ? preset.prompt : (initialPrompt || '')) + '</textarea></div>',
      '<button class="pd-btn" data-act="modal-close">' + esc(pdT('取消')) + '</button>' +
      '<button class="pd-btn pd-btn-primary" id="doc-preset-commit">' + esc(pdT('保存')) + '</button>');
    document.getElementById('doc-preset-commit').onclick = function () {
      var btn = this;
      var name = document.getElementById('doc-preset-name').value.trim();
      var prompt = document.getElementById('doc-preset-body').value.trim();
      if (!name || !prompt) { toast(pdT('名称和系统提示词不能为空')); return; }
      var list = docPromptPresets().slice();
      if (editing) {
        list = list.map(function (x) { return x.id === preset.id ? { id: x.id, name: name, prompt: prompt } : x; });
      } else {
        list.push({ id: 'dp-' + Date.now(), name: name, prompt: prompt });
      }
      btn.disabled = true;
      saveDocPromptPresets(list).then(function () {
        closeModal();
        toast(pdT('已保存'));
        if (onDone) { onDone(); } else if (route().section === 'documentAI') { renderMain(); }
      }).catch(function (er) { toast(er.message); btn.disabled = false; });
    };
  }

  function documentAIView() {
    var ai = host.config.documentAI || {};
    var configured = !!(ai.endpoint && ai.model);
    var presets = ai.promptPresets || [];
    documentImport = null;
    var presetRows = presets.length ? presets.map(function (p) {
      return '<div class="pd-ai-preset-row">' +
        '<div class="pd-ai-preset-main"><div class="pd-ai-preset-name">' + esc(p.name) + '</div><div class="pd-ai-preset-desc">' + esc(p.prompt) + '</div></div>' +
        '<button class="pd-btn" data-act="doc-ai-preset-use" data-id="' + esc(p.id) + '">' + esc(pdT('使用')) + '</button>' +
        '<button class="pd-icon-btn" data-act="doc-ai-preset-edit" data-id="' + esc(p.id) + '" title="' + esc(pdT('编辑')) + '" aria-label="' + esc(pdT('编辑')) + '">' + icon('pencil', 14) + '</button>' +
        '<button class="pd-icon-btn" data-act="doc-ai-preset-del" data-id="' + esc(p.id) + '" title="' + esc(pdT('删除')) + '" aria-label="' + esc(pdT('删除')) + '">' + icon('trash', 14) + '</button>' +
        '</div>';
    }).join('') : '<div class="pd-empty">' + esc(pdT('还没有自定义预设，可点击右上角新建')) + '</div>';
    return [
      '<div class="pd-card pd-ai-hero"><div class="pd-ai-hero-icon">' + icon('sparkles', 20) + '</div>' +
      '<div class="pd-ai-hero-info"><div class="pd-ai-hero-title">' + esc(pdT('AI 模型配置')) +
      '<span class="pd-tag' + (configured ? ' pd-tag-ok' : '') + '">' + esc(configured ? (ai.model || pdT('已配置')) : pdT('未配置')) + '</span></div>' +
      '<div class="pd-setting-desc">' + esc(pdT('文档问答与纯 AI 对话共用此配置，并在手机和电脑间同步。')) + '</div></div>' +
      '<button class="pd-btn" data-act="document-ai-import">' + icon('server', 15) + esc(pdT('从 CC Switch 选择')) + '</button></div>' +
      '<div id="doc-ai-provider" class="pd-ai-imported" hidden></div>' +
      '<div class="pd-h2">' + esc(pdT('模型服务')) + '</div>' +
      '<div class="pd-card pd-ai-card"><div class="pd-ai-grid">' +
      '<div class="pd-field"><label for="doc-ai-format">' + esc(pdT('接口格式')) + '</label><select class="pd-input" id="doc-ai-format">' +
      documentFormats.map(function (f) {
        return '<option value="' + f[0] + '"' + ((ai.format || 'chat_completions') === f[0] ? ' selected' : '') + '>' + f[1] + '</option>';
      }).join('') + '</select></div>' +
      '<div class="pd-field"><label for="doc-ai-model">' + esc(pdT('模型名称')) + '</label><input class="pd-input" id="doc-ai-model" placeholder="' + esc(pdT('如 gpt-4o / deepseek-chat')) + '" value="' + esc(ai.model || '') + '"></div>' +
      '</div>' +
      '<div class="pd-field"><label for="doc-ai-endpoint">' + esc(pdT('模型接口地址')) + '</label>' +
      '<input class="pd-input pd-mono" type="url" id="doc-ai-endpoint" placeholder="http(s)://…/v1/…" value="' + esc(ai.endpoint || '') + '"></div>' +
      '<div class="pd-field"><label class="pd-field-label-row" for="doc-ai-key"><span>' + esc(pdT('API 密钥')) + '</span>' +
      (ai.hasKey ? '<span class="pd-tag pd-tag-ok">' + esc(pdT('已保存密钥')) + '</span>' : '') + '</label>' +
      '<input autocomplete="new-password" class="pd-input pd-mono" type="password" id="doc-ai-key" placeholder="' + esc(ai.hasKey ? pdT('留空保留现有密钥') : pdT('填写 API 密钥')) + '"></div>' +
      '<div class="pd-field"><label for="doc-ai-context">' + esc(pdT('上下文轮数（1–100）')) + '</label>' +
      '<input class="pd-input" type="number" min="1" max="100" step="1" id="doc-ai-context" value="' + (ai.contextTurns || 20) + '">' +
      '<div class="pd-setting-desc">' + esc(pdT('每次请求携带最近多少轮历史对话')) + '</div></div>' +
      '<div class="pd-field"><div class="pd-field-label-row"><label for="doc-ai-system-prompt">' + esc(pdT('文档 AI 默认系统提示词')) + '</label>' +
      '<div class="pd-ai-preset-acts"><button type="button" class="pd-link" data-act="doc-ai-prompt-as-preset">' + esc(pdT('存为预设')) + '</button>' +
      '<button type="button" class="pd-link" data-act="doc-ai-prompt-reset">' + esc(pdT('恢复默认')) + '</button></div></div>' +
      '<textarea class="pd-input" id="doc-ai-system-prompt" rows="4" maxlength="8000" placeholder="' + esc(pdT('留空使用内置学习探索提示词：结合文档深入学习并主动扩展相关知识')) + '">' + esc(ai.systemPrompt || '') + '</textarea></div>' +
      '</div>' +
      '<div class="pd-ai-preset-head" style="margin-top:22px"><div class="pd-h2">' + esc(pdT('文档 AI 系统提示词预设')) + '</div>' +
      '<button class="pd-btn" data-act="doc-ai-preset-new">' + icon('plus', 15) + esc(pdT('新建预设')) + '</button></div>' +
      '<div class="pd-card pd-ai-preset-list">' + presetRows + '</div>' +
      '<div class="pd-savebar"><button class="pd-btn pd-btn-primary" data-act="document-ai-save">' + icon('save', 15) + esc(pdT('保存')) + '</button></div>',
      ''
    ];
  }

  function chooseDocumentProvider() {
    var kinds = Object.keys(AGENT);
    return Promise.all(kinds.map(function (kind) {
      return api('GET', P + '/api/agents/' + kind + '/providers').then(function (result) {
        return (result.list || []).map(function (p) { return { kind: kind, provider: p }; });
      }).catch(function () { return []; });
    })).then(function (groups) {
      var list = groups.flat();
      if (!list.length) { toast(pdT('没有可选的 CC Switch 供应商，可手动填写')); return; }
      if (route().section !== 'documentAI') { return; }
      modal(pdT('从 CC Switch 选择'), list.map(function (item, i) {
        var p = item.provider;
        return '<button class="pd-row pd-doc-provider-choice" data-act="document-ai-pick" data-index="' + i +
          '">' + icon('server', 18) + '<span class="pd-row-main"><span class="pd-row-line">' + esc(p.name) +
          '</span><span class="pd-row-sub">' + esc((AGENT[item.kind] || item.kind) + (p.host ? ' · ' + p.host : '')) + '</span></span></button>';
      }).join(''), pdH('<button data-act="modal-close" class="pd-btn">取消</button>'));
      modalRoot.querySelectorAll('[data-act="document-ai-pick"]').forEach(function (button) {
        button.addEventListener('click', function () { draftDocumentProvider(list[+button.dataset.index]); });
      });
    }).catch(function (er) { toast(er.message); });
  }

  function draftDocumentProvider(item) {
    var p = item.provider;
    api('GET', P + '/api/document-ai/provider?kind=' + item.kind + '&id=' + encodeURIComponent(p.id)).then(function (draft) {
      if (route().section !== 'documentAI' || !modalRoot.querySelector('[data-act="document-ai-pick"]')) { return; }
      confirmBox(pdT('用 CC Switch 配置覆盖表单？'), esc(p.name) + '<div class="pd-path">' + esc(draft.endpoint) + '</div>',
        pdT('覆盖并填入'), function () {
          document.getElementById('doc-ai-endpoint').value = draft.endpoint;
          document.getElementById('doc-ai-model').value = draft.model;
          document.getElementById('doc-ai-format').value = draft.format;
          var key = document.getElementById('doc-ai-key');
          key.value = '';
          key.placeholder = pdT(draft.hasKey ? '留空保留现有密钥' : '按供应商要求填写');
          var label = document.getElementById('doc-ai-provider');
          label.innerHTML = icon('check', 14) + '<span>' + esc(pdT('已从 CC Switch 导入：') + p.name) + '</span>';
          label.hidden = false;
          documentImport = { providerKind: item.kind, providerId: p.id, confirmImport: true, endpoint: draft.endpoint, format: draft.format };
        });
    }).catch(function (er) { toast(er.message); });
  }

  function checkDocumentProviderDraft() {
    if (!documentImport) { return; }
    if (document.getElementById('doc-ai-endpoint').value.trim() !== documentImport.endpoint ||
        document.getElementById('doc-ai-format').value !== documentImport.format) {
      documentImport = null;
      document.getElementById('doc-ai-provider').hidden = true;
      document.getElementById('doc-ai-key').placeholder = pdT('按供应商要求填写');
    }
  }

  function saveDocumentAI(button) {
    var turns = parseInt(document.getElementById('doc-ai-context').value, 10);
    if (!(turns >= 1 && turns <= 100)) { toast(pdT('请输入 1 到 100 之间的上下文轮数')); return; }
    var sysPromptEl = document.getElementById('doc-ai-system-prompt');
    var body = {
      endpoint: document.getElementById('doc-ai-endpoint').value,
      model: document.getElementById('doc-ai-model').value,
      format: document.getElementById('doc-ai-format').value,
      key: document.getElementById('doc-ai-key').value,
      contextTurns: turns,
      systemPrompt: sysPromptEl ? sysPromptEl.value : '',
      promptPresets: docPromptPresets()
    };
    if ((body.endpoint.trim() && !body.model.trim()) || (!body.endpoint.trim() && body.model.trim()) ||
        (!body.endpoint.trim() && !body.model.trim() && !body.systemPrompt.trim())) {
      toast(pdT('请填写模型接口地址和模型名称'));
      return;
    }
    if (documentImport) {
      body.providerId = documentImport.providerId;
      body.providerKind = documentImport.providerKind;
      body.confirmImport = true;
    }
    button.disabled = true;
    api('PUT', P + '/api/document-ai', body).then(function () {
      toast(pdT('已保存'));
      return loadHost();
    }).then(function () {
      if (route().section === 'documentAI') { renderMain(); }
    }).catch(function (er) { toast(er.message); }).finally(function () { button.disabled = false; });
  }

  function setting(ic, color, name, desc, id, on) {
    return '<div class="pd-setting">' + tileHtml(ic, color) + '<div class="pd-setting-text"><div>' + name + '</div><div class="pd-setting-desc">' + desc + '</div></div>' + toggle(id, on) + '</div>';
  }
  function toggle(id, on, disabled) { return '<label class="pd-switch"><input type="checkbox" id="' + id + '"' + (on ? ' checked' : '') + (disabled ? ' disabled' : '') + '><span></span></label>'; }
  function fmtFp(fp) { return ((fp || '').toUpperCase().match(/.{1,4}/g) || []).join(' '); }
  function platformName(p) { return { ios: 'iOS', android: 'Android', darwin: 'macOS', windows: 'Windows', web: pdT('浏览器') }[p] || p || pdT('未知'); }
  function ago(ms) {
    if (!ms) { return pdT('从未在线'); }
    var d = (Date.now() - ms) / 1000;
    if (d < 60) { return pdT('刚刚在线'); }
    if (d < 3600) { return Math.floor(d / 60) + pdT(' 分钟前在线'); }
    if (d < 86400) { return Math.floor(d / 3600) + pdT(' 小时前在线'); }
    return Math.floor(d / 86400) + pdT(' 天前在线');
  }

  function overviewView() {
    if (!host) { return ['', '']; }
    var online = host.devices.filter(function (d) { return d.online && d.platform !== 'computer'; }).length;
    var paired = host.devices.filter(function (d) { return !d.revoked && d.platform !== 'computer'; }).length;
    var addrs = (host.addresses || []).map(function (a) {
      return '<div><span class="pd-mono">' + esc(a.ip) + '</span> <span class="pd-tag' + (a.kind === 'tailscale' ? '' : ' pd-tag-ok') + '">' + (a.kind === 'tailscale' ? 'Tailscale' : pdT('局域网')) + '</span></div>';
    }).join('') || pdH('<span class="pd-muted">未检测到局域网或 Tailscale 地址</span>');
    var agents = (host.agents || []).map(function (a) {
      var n = sessions.filter(function (s) { return s.kind === a.kind; }).length;
      return '<button class="pd-agent' + (a.installed ? '' : ' off') + '" data-act="agent" data-kind="' + esc(a.kind) + '"' + (a.installed ? '' : ' disabled') + '>' + avatarHtml(a.kind) +
        '<div style="min-width:0;flex:1"><div>' + esc(a.label) + '</div><div class="pd-muted" style="font-size:0.75rem">' + (a.installed ? esc(a.version || pdT('已安装')) + (n ? ' · ' + n + pdT(' 个会话') : '') : pdT('未安装')) + '</div></div>' +
        (a.installed ? '<span class="pd-muted">' + icon('chevron-right', 16) + '</span>' : '') + '</button>';
    }).join('');
    return ['<div class="pd-hero" data-settings-live="host"><div class="pd-hero-icon">' + icon('monitor', 26) + '</div><div><div class="pd-hero-name">' + esc(host.host.name) + pdH('</div><div class="pd-hero-state"><i></i>运行中 · 端口 ') + host.host.port + '</div></div>' +
      '<div class="pd-stats"><div><b>' + online + pdH('</b><span>在线手机</span></div><div><b>') + paired + pdH('</b><span>已配对</span></div><div><b>') + host.workspaces.length + pdH('</b><span>工作区</span></div></div></div>') +
      pdH('<div class="pd-h2">连接</div><div class="pd-card" data-settings-live="addresses"><dl class="pd-kv"><dt>访问地址</dt><dd>') + addrs + pdH('</dd><dt>证书指纹</dt><dd class="pd-mono" style="font-size:0.75rem">') + esc(fmtFp(host.host.fingerprint)) + '</dd></dl></div>' +
      remoteCard() +
      pdH('<div class="pd-h2">AI 编程工具</div><div class="pd-agents" data-settings-live="agents">') + agents + '</div>',
      '<button class="pd-btn pd-btn-primary" data-act="pair">' + icon('qr-code', 16) + pdH('配对新手机</button>')];
  }

  /** remoteCard：异地连接（Tailscale）状态与下载入口 */
  function remoteCard() {
    var r = host.remote || { state: 'missing', addresses: [] };
    var desc, act = '';
    if (r.state === 'ready') {
      desc = pdT('已连通，手机在外面用流量也能连接：') + r.addresses.map(function (ip) { return '<span class="pd-mono">' + esc(ip) + '</span>'; }).join('、');
    } else if (r.state === 'offline') {
      desc = pdT('已安装 Tailscale，但还没登录或没打开。打开 Tailscale 并登录后，这里会显示 Tailscale 地址。');
      act = '<button class="pd-btn" data-act="remote-check">' + icon('refresh-cw', 16) + pdH('重新检测</button>');
    } else {
      desc = pdT('不在同一个局域网时，电脑和手机都装上 Tailscale（基于 WireGuard 的加密组网，免费）并登录同一个账号即可连接。');
      act = '<button class="pd-btn pd-btn-primary" data-act="remote-download">' + icon('download', 16) + pdH('下载 Tailscale</button>');
    }
    var tag = { ready: pdH('<span class="pd-tag pd-tag-ok">已连通</span>'), offline: pdH('<span class="pd-tag">未登录</span>'), missing: pdH('<span class="pd-tag">未安装</span>') }[r.state];
    // 电脑开着 Clash 等的 TUN 模式：提示放行 Tailscale，并给出可粘贴的 Clash 扩展脚本
    var tun = (r.proxyTun && r.proxyTun.length) ? '<div class="pd-setting">' + tileHtml('shield', 'var(--pd-tile-amber)') +
      pdH('<div class="pd-setting-text"><div>检测到代理的 TUN 模式 <span class="pd-tag">') + esc(r.proxyTun.join('、')) + '</span></div>' +
      pdH('<div class="pd-setting-desc">可用分流脚本：Claude、Codex 与谷歌走住宅出口，其他走基础节点，手机经 Tailscale 仍能连上。</div></div>') +
      '<button class="pd-btn" data-act="clash-script">' + icon('copy', 16) + pdH('Clash 分流脚本</button></div>') : '';
    return pdH('<div class="pd-h2">异地连接</div><div class="pd-card" data-settings-live="remote"><div class="pd-setting">') + tileHtml('wifi', 'var(--pd-tile-blue)') +
      '<div class="pd-setting-text"><div>Tailscale ' + tag + '</div><div class="pd-setting-desc">' + desc + '</div></div>' + act + '</div>' + tun + '</div>';
  }

  function workspacesView() {
    var rows = host.workspaces.map(function (w) {
      return '<tr><td><div class="pd-name">' + tileHtml('folder', 'var(--pd-tile-blue)') + esc(w.name) + '</div></td><td class="pd-path">' + esc(w.rootPath) + '</td>' +
        '<td><span class="pd-tag' + (w.readOnly ? '' : ' pd-tag-ok') + '">' + (w.readOnly ? pdT('只读') : pdT('读写')) + '</span></td>' +
        '<td><div class="pd-actions"><button class="pd-link" data-act="ws-edit" data-id="' + esc(w.id) + pdH('">编辑</button><button class="pd-link pd-link-danger" data-act="ws-del" data-id="') + esc(w.id) + pdH('">删除</button></div></td></tr>');
    }).join('');
    var warns = host.workspaces.filter(function (w) { return w.warning; }).map(function (w) {
      var match = /^」位于「(文稿|桌面|下载)」/.exec(w.warning.slice(w.name.length + 1));
      var message = match ? pdT('「ZX0XZ」位于「ZX1XZ」目录下，首次访问时 macOS 会弹出授权提示。建议把工作区放在 ~/Workspace 这类非受保护目录。', [w.name, pdT(match[1])]) : w.warning;
      return '<div class="pd-warn">' + icon('alert-triangle', 16) + '<div>' + esc(message) + '</div></div>';
    }).join('');
    return ['<div class="pd-card">' + (rows ? pdH('<table class="pd-table pd-ws-table"><tr><th>名称</th><th>路径</th><th style="width:70px">权限</th><th style="width:100px">操作</th></tr>') + rows + '</table>' : pdH('<div class="pd-empty">还没有工作区</div>')) + '</div>' + warns,
      '<button class="pd-btn pd-btn-primary" data-act="ws-add">' + icon('plus', 16) + pdH('添加工作区</button>')];
  }

  function devicesView() {
    var computers = (host.computers || []).map(function (peer) {
      return '<div class="pd-setting">' + tileHtml('monitor', 'var(--pd-tile-blue)') +
        '<div class="pd-setting-text"><div>' + esc(peer.name) + '</div><div class="pd-setting-desc">' + esc(peer.address) + '</div></div>' +
        '<div class="pd-actions"><a class="pd-btn" href="' + computerURL(peer.id) + '">' + esc(pdT('打开')) + '</a>' +
        '<button class="pd-link pd-link-danger" data-act="computer-forget" data-id="' + esc(peer.id) + '" data-name="' + esc(peer.name) + '">' + esc(pdT('移除')) + '</button></div></div>';
    }).join('');
    var isComputerToken = function (d) {
      return d && (d.platform === 'computer' || d.platform === 'windows' || d.platform === 'darwin' || d.platform === 'linux');
    };
    var rows = host.devices.filter(function (d) { return !isComputerToken(d); }).map(function (d) {
      var status = d.revoked ? pdH('<span class="pd-tag">已吊销</span>') : d.online ? pdH('<span class="pd-tag pd-tag-ok">在线</span>') : '<span class="pd-muted">' + ago(d.lastSeen) + '</span>';
      var act = d.online && !d.revoked ? '<button class="pd-link pd-link-danger" data-act="dev-revoke" data-id="' + esc(d.id) + '" data-name="' + esc(d.name) + '">' + esc(pdT('吊销')) + '</button>'
        : '<button class="pd-link pd-link-danger" data-act="dev-remove" data-id="' + esc(d.id) + '" data-name="' + esc(d.name) + '">' + esc(pdT('移除')) + '</button>';
      return '<tr data-device-row="' + esc(d.id) + '"><td><div class="pd-name">' + tileHtml(d.platform === 'darwin' || d.platform === 'windows' ? 'monitor' : 'smartphone', d.revoked ? 'var(--pd-tile-ink)' : 'var(--pd-tile-teal)') + esc(d.name) + '</div></td><td class="pd-muted pd-hide-s">' + esc(platformName(d.platform)) + '</td><td>' + status + '</td><td>' + act + '</td></tr>';
    }).join('');
    return [pdH('<div class="pd-h2">电脑互连</div><div class="pd-card" data-settings-live="computers"><div class="pd-setting">') +
      '<div class="pd-setting-text">' + esc(pdT('复制本机连接串，或粘贴另一台电脑的连接串。')) + '</div><div class="pd-actions pd-computer-pair-actions">' +
      '<button class="pd-btn" data-act="computer-invite">' + esc(pdT('复制连接串')) + '</button>' +
      '<button class="pd-btn pd-btn-primary" data-act="computer-connect">' + esc(pdT('连接电脑')) + '</button></div></div>' + computers + '</div>' +
      pdH('<div class="pd-h2">已授权设备</div>') +
      '<div class="pd-card" data-settings-live="devices">' + (rows ? pdH('<table class="pd-table"><tr><th>名称</th><th class="pd-hide-s">系统</th><th>状态</th><th style="width:70px">操作</th></tr>') + rows + '</table>' : pdH('<div class="pd-empty">还没有配对的设备</div>')) + '</div>',
      (host.devices.some(function (d) { return !isComputerToken(d) && (!d.online || d.revoked); }) ? '<button class="pd-btn" data-act="dev-remove-offline">' + icon('trash', 16) + pdH('移除全部不在线设备</button>') : '') +
      '<button class="pd-btn pd-btn-primary" data-act="pair">' + icon('qr-code', 16) + pdH('配对新手机</button>')];
  }

  function transferView() {
    var c = host.config, n = c.notify || {};
    var receiveOn = !c.assistantSync || c.assistantSync.receive !== false;
    return [pdH('<div class="pd-h2">收件目录</div><div class="pd-card"><div class="pd-form-grid" style="grid-template-columns:1fr">') +
      pdH('<div class="pd-form-row"><div class="pd-field"><label for="inbox">两端互传的文件存到这里的日期文件夹</label><input class="pd-input pd-mono" id="inbox" value="') + esc(c.transfer.inboxDir) + '"></div>' +
      pdH('<button class="pd-btn" data-act="pick-folder" data-target="inbox" data-prompt="选择收件目录">') + icon('folder-search', 16) + pdH('选择…</button>') +
      pdH('<button class="pd-btn" data-act="open-inbox" title="在访达中打开" aria-label="打开收件目录">') + icon('folder-open', 16) + '</button></div></div>' +
      '<div class="pd-setting">' + tileHtml('pause', 'var(--pd-tile-amber)') + pdH('<div class="pd-setting-text"><div>暂停所有传输</div><div class="pd-setting-desc">暂停期间手机会自动等待，恢复后继续</div></div>') + toggle('pause-all', host.transfersPaused) + '</div></div>' +
      pdH('<div class="pd-h2">其他设备的文件</div><div class="pd-card">') +
      '<div class="pd-setting">' + tileHtml('download', 'var(--pd-tile-blue)') + pdH('<div class="pd-setting-text"><div>接收其他设备发来的文件</div><div class="pd-setting-desc">已配对电脑发来的文件会先出现「接收」提示</div></div>') +
      toggle('assistant-receive', receiveOn) + '</div>' +
      '<div class="pd-setting">' + tileHtml('folder', 'var(--pd-tile-teal)') + pdH('<div class="pd-setting-text"><div>自动接收小于 10 MB 的文件</div><div class="pd-setting-desc">大文件仍然需要点一下接收</div></div>') +
      toggle('assistant-small', !!(c.assistantSync && c.assistantSync.autoSmall), !receiveOn) + '</div></div>' +
      pdH('<div class="pd-h2">后台通知</div><div class="pd-card"><div class="pd-form-grid">') +
      pdH('<div class="pd-field"><label for="nkind">推送方式</label><select class="pd-input" id="nkind"><option value="">不推送</option><option value="ntfy"') + (n.kind === 'ntfy' ? ' selected' : '') + '>ntfy</option><option value="bark"' + (n.kind === 'bark' ? ' selected' : '') + '>Bark</option></select></div>' +
      pdH('<div class="pd-field"><label for="nurl">服务地址</label><input class="pd-input" id="nurl" placeholder="https://ntfy.sh" value="') + esc(n.url) + '"></div>' +
      pdH('<div class="pd-field"><label for="ntopic">主题或设备密钥</label><input class="pd-input" id="ntopic" value="') + esc(n.topic) + '"></div></div>' +
      pdH('<div class="pd-notify-tip"><div class="pd-setting-desc">手机上安装 ntfy 并订阅同一个主题。手机 App 不在线时，待审批和任务完成会推送到 ntfy，点通知直接打开对应聊天；可在聊天右上角关闭某个会话的提醒。</div>') +
      '<div class="pd-actions"><button class="pd-btn" data-act="notify-random">' + icon('refresh-cw', 16) + pdH('生成随机主题</button><button class="pd-btn" data-act="notify-test">') + icon('send', 16) + pdH('发送测试通知</button></div></div></div>') +
      pdH('<div class="pd-savebar"><button class="pd-btn pd-btn-primary" data-act="save-transfer">保存</button></div>'), ''];
  }

  function securityView() {
    var f = host.config.features;
    var c = host.control || {};
    var caps = c.capabilities || {};
    var permHtml = '';
    if (caps.platform === 'darwin') {
      var axOk = !!caps.accessibilityGranted;
      var scrOk = !!caps.screenGranted;
      permHtml = '<div class="pd-h2">' + esc(pdT('系统控制权限（macOS）')) + '</div><div class="pd-card" data-settings-live="control-permissions">' +
        '<div class="pd-setting">' + tileHtml('key-round', axOk ? 'var(--pd-tile-green)' : 'var(--pd-tile-amber)') +
        '<div class="pd-setting-text"><div>' + esc(pdT('辅助功能（鼠键与窗口切换）')) + ' <span class="pd-tag ' + (axOk ? 'pd-tag-ok' : '') + '">' + esc(pdT(axOk ? '已授权' : '未授权')) + '</span></div>' +
        '<div class="pd-setting-desc">' + esc(pdT('用于控制鼠标移动、按键输入和切换应用窗口')) + '</div></div>' +
        (!axOk ? '<button class="pd-btn" data-act="ctl-perm" data-kind="accessibility">' + esc(pdT('去授权')) + '</button>' : '') + '</div>' +
        '<div class="pd-setting">' + tileHtml('monitor', scrOk ? 'var(--pd-tile-green)' : 'var(--pd-tile-amber)') +
        '<div class="pd-setting-text"><div>' + esc(pdT('屏幕录制（实时画面与窗口标题）')) + ' <span class="pd-tag ' + (scrOk ? 'pd-tag-ok' : '') + '">' + esc(pdT(scrOk ? '已授权' : '未授权')) + '</span></div>' +
        '<div class="pd-setting-desc">' + esc(pdT('用于向手机回传电脑屏幕画面并读取窗口名称')) + '</div></div>' +
        (!scrOk ? '<button class="pd-btn" data-act="ctl-perm" data-kind="screen">' + esc(pdT('去授权')) + '</button>' : '') + '</div>' +
        '<div class="pd-savebar"><button class="pd-btn" data-act="ctl-refresh">' + icon('refresh-cw', 14) + esc(pdT('刷新权限状态')) + '</button>' +
        '<button class="pd-btn" data-act="restart-service">' + icon('rotate-ccw', 14) + esc(pdT('重启电脑端服务')) + '</button></div></div>';
    }
    return ['<div class="pd-card">' +
      setting('bot', 'var(--pd-tile-indigo)', pdT('Agent 会话'), pdT('向电脑上的 AI 编程工具发送提示词'), 'f-agents', f.agents) +
      setting('terminal', 'var(--pd-tile-ink)', pdT('终端'), pdT('手机可在电脑上执行任意命令，每次进入需验证指纹或面容'), 'f-terminal', f.terminal) +
      setting('pencil', 'var(--pd-tile-amber)', pdT('文件编辑'), pdT('可保存、重命名、移动和删除工作区文件'), 'f-fileEdit', f.fileEdit) +
      setting('mouse-pointer-click', 'var(--pd-tile-teal)', pdT('远程控制电脑鼠键'), pdT('允许已配对手机控制鼠标、键盘、切换窗口，并在控制期间保持不熄屏'), 'f-remoteControl', !!f.remoteControl) +
      setting('shield-alert', 'var(--pd-tile-blue)', pdT('拦截高危系统快捷键'), pdT('远程控制时屏蔽锁屏、强制退出等系统组合键，防止误锁失联'), 'f-blockDangerous', f.blockDangerous !== false) +
      '<div class="pd-setting">' + tileHtml('clock', 'var(--pd-tile-blue)') + pdH('<div class="pd-setting-text"><div>终端空闲自动结束</div><div class="pd-setting-desc">没有输入也没有连接超过设定小时数后结束</div></div>') +
      '<input class="pd-input" id="idle" type="number" min="1" max="720" style="width:80px" value="' + host.config.terminalIdleHours + pdH('" aria-label="小时"></div></div>') +
      permHtml +
      pdH('<div class="pd-h2">操作记录</div><div class="pd-card" id="audit"><div class="pd-empty">正在加载…</div></div>'), ''];
  }

  function appearanceView() {
    var view = PDX.appearanceHtml();
    var font = load('pd.markdownFont', 'sans');
    var presets = [75, 85, 100, 115, 130, 150, 175, 200];
    view[0] += '<div class="pd-h2">' + esc(pdT('界面字号')) + '</div>' +
      '<div class="pd-card"><div class="pd-setting pd-setting-stack">' + tileHtml('type', 'var(--pd-tile-indigo)') +
      '<div class="pd-setting-text"><div>' + esc(pdT('全局字号')) + '</div></div>' +
      '<div class="pd-opacity-ctrl">' +
      '<button type="button" class="pd-btn" data-act="font-scale-step" data-d="-5" aria-label="' + esc(pdT('字号减小')) + '">-</button>' +
      '<input type="range" id="app-font-scale" min="' + FONT_SCALE_MIN + '" max="' + FONT_SCALE_MAX + '" step="1" value="' + fontScale + '" aria-label="' + esc(pdT('界面字号')) + '">' +
      '<button type="button" class="pd-btn" data-act="font-scale-step" data-d="5" aria-label="' + esc(pdT('字号增大')) + '">+</button>' +
      '<span id="app-font-scale-val" class="pd-mono">' + fontScale + '%</span>' +
      '<button type="button" class="pd-btn" data-act="font-scale-reset">' + esc(pdT('还原')) + '</button></div></div>' +
      '<div class="pd-font-presets">' + presets.map(function (p) {
        return '<button type="button" class="pd-btn' + (fontScale === p ? ' active' : '') + '" data-act="font-scale-set" data-val="' + p + '">' + p + '%</button>';
      }).join('') + '</div></div>';
    view[0] += '<div class="pd-h2">' + esc(pdT('窗口透明度')) + '</div>' +
      '<div class="pd-card"><div class="pd-setting pd-setting-stack">' + tileHtml('sliders-horizontal', 'var(--pd-tile-blue)') +
      '<div class="pd-setting-text"><div>' + esc(pdT('窗口不透明度')) + '</div>' +
      '<div class="pd-setting-desc">' + esc(pdT('配合窗口置顶使用时，方便透过窗口对照查看其他页面内容')) + '</div></div>' +
      '<div class="pd-opacity-ctrl"><input type="range" id="win-opacity" min="35" max="100" step="1" value="' + winOpacity + '" aria-label="' + esc(pdT('窗口不透明度')) + '">' +
      '<span id="win-opacity-val" class="pd-mono">' + winOpacity + '%</span>' +
      '<button class="pd-btn" data-act="opacity-reset">' + esc(pdT('还原')) + '</button></div></div></div>';
    view[0] += '<div class="pd-card pd-document-ai"><div class="pd-field"><label for="markdown-font">' + esc(pdT('Markdown 字体')) + '</label>' +
      '<select class="pd-input" id="markdown-font">' +
      '<option value="sans"' + (font === 'sans' ? ' selected' : '') + '>Noto Sans SC</option>' +
      '<option value="serif"' + (font === 'serif' ? ' selected' : '') + '>Noto Serif SC</option>' +
      '<option value="wenkai"' + (font === 'wenkai' ? ' selected' : '') + '>LXGW WenKai TC</option>' +
      '</select></div><div class="pd-markdown-font-preview"><div class="pd-md"><strong>中文</strong> Bold</div></div><p class="pd-muted">' +
      esc(pdT('Markdown 内容使用应用内置字体，不受系统字体设置影响。')) + '</p></div>';
    view[0] += pdH('<div class="pd-card pd-document-ai"><div class="pd-field"><label for="app-language">界面语言 / Language</label>') +
      '<select class="pd-input" id="app-language">' + PdI18n.options() + '</select></div></div>';
    return view;
  }

  function aboutView() {
    return [pdH('<div class="pd-card"><dl class="pd-kv"><dt>版本</dt><dd>') + esc(host.host.version) + pdH('</dd><dt>数据目录</dt><dd class="pd-mono" style="font-size:0.75rem">') + esc(host.dataDir) + '</dd></dl></div>' +
      '<div class="pd-savebar" style="justify-content:flex-start"><button class="pd-btn pd-btn-danger" data-act="quit">' + icon('log-out', 16) + pdH('退出服务</button></div>'), ''];
  }

  function loadAudit() {
    api('GET', '/admin/api/audit').then(function (list) {
      var el = document.getElementById('audit');
      if (!el) { return; }
      var names = { desktop: pdT('电脑') };
      host.devices.forEach(function (d) { names[d.id] = d.name; });
      if (!list.length) { el.innerHTML = pdH('<div class="pd-empty">暂无记录</div>'); return; }
      el.innerHTML = pdH('<table class="pd-table" style="font-size:0.75rem"><tr><th>时间</th><th>设备</th><th>操作</th><th class="pd-hide-s">详情</th></tr>') + list.slice(0, 100).map(function (a) {
        var detail = JSON.stringify(a.detail) || '';
        if (detail.length > 160) { detail = detail.slice(0, 160) + '…'; }
        return '<tr><td class="pd-nowrap">' + fmtTime(a.createdAt) + '</td><td class="pd-nowrap">' + esc(names[a.deviceId] || pdT('电脑')) + '</td><td class="pd-nowrap">' + esc(a.action) + '</td><td class="pd-hide-s pd-path">' + esc(detail) + '</td></tr>';
      }).join('') + '</table>';
    }).catch(function () {});
  }

  /* ---------- 配对 ---------- */
  function showComputerInvite() {
    api('POST', '/admin/api/pair/start').then(function (p) {
      if (!(p.addresses || []).length) { toast(pdT('未检测到局域网地址')); return; }
      modal(pdT('复制连接串'),
        '<div class="pd-field"><label for="computer-invite">' + esc(pdT('把这段连接串粘贴到另一台电脑的「连接电脑」。5 分钟内有效。')) + '</label>' +
        '<textarea class="pd-input pd-mono" id="computer-invite" rows="4" readonly>' + esc(p.qrText) + '</textarea></div>',
        '<button class="pd-btn pd-btn-primary" id="computer-copy">' + esc(pdT('复制')) + '</button>');
      var field = document.getElementById('computer-invite');
      document.getElementById('computer-copy').onclick = function () { field.select(); copyText(p.qrText); };
    }).catch(function (e) { toast(e.message); });
  }

  function showComputerConnect() {
    modal(pdT('连接电脑'),
      '<form id="computer-connect-form"><div class="pd-field"><label for="computer-ticket">' + esc(pdT('粘贴目标电脑的连接串')) + '</label>' +
      '<textarea class="pd-input pd-mono" id="computer-ticket" rows="4" maxlength="8200" required></textarea></div>' +
      '<div class="pd-muted" id="computer-connect-status" role="status"></div></form>',
      '<button class="pd-btn pd-btn-primary" form="computer-connect-form" type="submit">' + esc(pdT('连接电脑')) + '</button>');
    var form = document.getElementById('computer-connect-form');
    var field = document.getElementById('computer-ticket');
    field.focus();
    var status = document.getElementById('computer-connect-status');
    var button = modalRoot.querySelector('[form="computer-connect-form"]');
    form.onsubmit = function (e) {
      e.preventDefault();
      if (button.disabled) { return; }
      button.disabled = true;
      status.textContent = pdT('请在目标电脑上点「允许」');
      api('POST', '/admin/api/computers', { ticket: field.value.trim() }).then(function (peer) {
        if (form.isConnected) { location.href = computerURL(peer.id); }
        else { loadHost(); }
      }).catch(function (error) {
        status.textContent = error.message;
        button.disabled = false;
      });
    };
  }

  function pairBody() {
    if (!pairInfo) { return pdH('<div class="pd-pair-body"><div class="pd-pair-title">配对新手机</div><div class="pd-muted">正在生成配对码…</div></div>'); }
    var addr = (pairInfo.addresses || [])[0] || pdT('未检测到局域网地址');
    return pdH('<div class="pd-pair-body"><div class="pd-pair-title">配对新手机</div>') +
      pdH('<div class="pd-qr"><img alt="配对二维码" src="') + esc(pairInfo.qr) + '"></div><div class="pd-muted" id="pair-left">' + countdownText() + '</div>' +
      pdH('<div class="pd-steps"><div class="pd-step"><div class="pd-stepnum">1</div><div>在手机上打开 PocketDesk，点消息页右上角「+ → 扫一扫」</div></div>') +
      pdH('<div class="pd-step"><div class="pd-stepnum">2</div><div>对准上方二维码扫描，或手动输入下方配对码</div></div>') +
      pdH('<div class="pd-step"><div class="pd-stepnum">3</div><div>在电脑上点击「允许」完成配对</div></div></div>') +
      pdH('<div class="pd-codebox"><div><div class="pd-muted" style="font-size:0.6875rem">手动配对码</div><div class="pd-code-big">') + esc(pairInfo.code) + '</div></div>' +
      '<div class="pd-muted" style="font-size:0.6875rem;text-align:right">' + esc(pairInfo.hostName) + '<br><span class="pd-mono">' + esc(addr) + '</span></div></div>' +
      pdH('<div style="display:flex;gap:8px"><button class="pd-btn" data-act="pair-refresh">换一个配对码</button><button class="pd-btn" data-act="pair-close">关闭</button></div></div>');
  }
  function countdownText() {
    if (!pairInfo) { return ''; }
    var left = Math.max(0, Math.floor((pairInfo.expiresAt - Date.now()) / 1000));
    if (left === 0) { return pdT('配对码已过期，请点「换一个配对码」'); }
    return pdH('配对码 5 分钟内有效，剩余 <span class="pd-countdown">') + pad(Math.floor(left / 60)) + ':' + pad(left % 60) + '</span>';
  }
  /** isComputerDevice：是否为电脑端令牌（互连或同步记录），不是手机 */
  function isComputerDevice(d) {
    return d && (d.platform === 'computer' || d.platform === 'windows' || d.platform === 'darwin' || d.platform === 'linux');
  }
  /** hasNewPairedPhone：配对开始后是否出现了新授权的手机 */
  function hasNewPairedPhone(devices) {
    if (!pairBaseline) { return false; }
    return (devices || []).some(function (d) {
      return !isComputerDevice(d) && !d.revoked && !pairBaseline[d.id];
    });
  }
  /** startPair：生成配对码；主窗口里以弹窗显示，独立配对窗口占满 */
  function startPair() {
    pairInfo = null;
    pairBaseline = {};
    ((localHost && localHost.devices) || (host && host.devices) || []).forEach(function (d) { pairBaseline[d.id] = true; });
    showPair();
    api('POST', '/admin/api/pair/start').then(function (p) {
      pairInfo = p;
      showPair();
      clearInterval(pairTimer);
      pairTimer = setInterval(function () { var el = document.getElementById('pair-left'); if (el) { el.innerHTML = countdownText(); } }, 1000);
    }).catch(function (e) { toast(e.message); });
  }
  /** showPair：主窗口里以弹窗显示（标题栏可关闭，内容可滚动），独立配对窗口占满 */
  function showPair() {
    if (route().page === 'pair') { render(); return; }
    modalRoot.innerHTML = pdH('<div class="pd-scrim" data-act="pair-close"><div class="pd-dialog pd-pair-dialog" role="dialog" aria-modal="true" aria-label="配对新手机">') +
      pdH('<div class="pd-dialog-head"><div class="pd-dialog-title">配对新手机</div><button class="pd-icon-btn" data-act="pair-close" aria-label="关闭">') + icon('x', 18) + '</button></div>' +
      '<div class="pd-pair-scroll">' + pairBody() + '</div></div></div>';
  }
  function closePair() {
    api('POST', '/admin/api/pair/cancel').catch(function () {});
    clearInterval(pairTimer);
    pairInfo = null;
    pairBaseline = null;
    if (route().page === 'pair') { location.hash = 'settings/devices'; } else { closeModal(); }
  }
  /** finishPair：配对成功后退出扫码界面，回到之前的页面或设备设置页 */
  function finishPair() {
    api('POST', '/admin/api/pair/cancel').catch(function () {});
    clearInterval(pairTimer);
    pairTimer = null;
    pairInfo = null;
    pairBaseline = null;
    if (route().page === 'pair') {
      var prev = navStack.length ? navStack[navStack.length - 1] : '';
      if (!prev || prev === '#pair') { prev = '#settings/devices'; }
      navSkippingPush = true;
      location.hash = prev.replace(/^#/, '');
    } else {
      closeModal();
    }
  }

  /* ---------- 弹窗 ---------- */
  var modalFocus = null;
  function modal(t, body, foot) {
    if (!modalRoot.contains(document.activeElement)) { modalFocus = document.activeElement; }
    modalRoot.innerHTML = '<div class="pd-scrim" data-act="modal-close"><div class="pd-dialog" role="dialog" aria-modal="true" aria-label="' + esc(t) + '">' +
      '<div class="pd-dialog-head"><div class="pd-dialog-title">' + esc(t) + pdH('</div><button class="pd-icon-btn" data-act="modal-close" aria-label="关闭">') + icon('x', 18) + '</button></div>' +
      '<div class="pd-modal-body">' + body + '</div><div class="pd-dialog-foot">' + foot + '</div></div></div>';
    var first = modalRoot.querySelector('.pd-modal-body input:not([disabled]), .pd-modal-body textarea:not([disabled]), .pd-modal-body select:not([disabled])') ||
      modalRoot.querySelector('.pd-dialog-foot button:not([disabled]), .pd-dialog-head button');
    if (first) { first.focus({ preventScroll: true }); }
  }
  function closeModal() {
    if (!modalRoot.childElementCount) { return; }
    modalRoot.innerHTML = '';
    if (modalFocus && modalFocus.isConnected) { modalFocus.focus({ preventScroll: true }); }
    modalFocus = null;
  }
  function confirmBox(t, text, okLabel, onOk) {
    modal(t, '<div>' + text + '</div>', pdH('<button class="pd-btn" data-act="modal-close">取消</button><button class="pd-btn pd-btn-danger" id="confirm-ok">') + okLabel + '</button>');
    document.getElementById('confirm-ok').onclick = function () { closeModal(); onOk(); };
  }
  function imagePreview(t, src, actions, seq) { PDX.viewer(t, src, actions, seq); }
  function workspaceForm(w) {
    w = w || { id: '', name: '', rootPath: '', readOnly: false };
    modal(w.id ? pdT('编辑工作区') : pdT('添加工作区'),
      pdH('<div class="pd-field"><label for="wname">名称</label><input class="pd-input" id="wname" value="') + esc(w.name) + '"></div>' +
      pdH('<div class="pd-form-row"><div class="pd-field"><label for="wpath">文件夹路径</label><input class="pd-input pd-mono" id="wpath" value="') + esc(w.rootPath) + pdH('" placeholder="点右侧按钮选择文件夹"></div>') +
      pdH('<button class="pd-btn" data-act="pick-folder" data-target="wpath" data-name="wname" data-prompt="选择工作区文件夹">') + icon('folder-open', 16) + pdH('选择…</button></div>') +
      '<label class="pd-check-line"><input type="checkbox" id="wro"' + (w.readOnly ? ' checked' : '') + pdH('>只读（手机上不能修改）</label>'),
      pdH('<button class="pd-btn" data-act="modal-close">取消</button><button class="pd-btn pd-btn-primary" data-act="ws-save" data-id="') + esc(w.id) + pdH('">保存</button>'));
  }

  /** newSession：新建会话对话框（选择工作目录，可选电脑上任意文件夹） */
  function newSession(kind, auto) { PDX.newSession({ kind: kind, auto: auto }); }

  /* ---------- 电脑端状态与配对请求 ---------- */
  async function loadRemoteHost() {
    var first = !computerConnected;
    try {
      var result = await Promise.all([
        api('GET', P + '/api/host'), api('GET', P + '/api/ws'), api('GET', P + '/api/document-ai').catch(function () { return {}; })
      ]);
      var remote = result[0];
      host = {
        host: remote, workspaces: result[1] || [], agents: remote.agents || [], devices: [],
        config: { features: remote.features, autoApprove: remote.autoApprove, documentAI: result[2] }
      };
      computerConnected = true;
      computerError = '';
      api('GET', phonesBase()).then(updateFilePhones).catch(function () {});
      if (first) {
        renderMain();
        loadSessions().then(renderMain).catch(function (e) { toast(e.message); });
        refreshPins();
        if (route().page === 'phone' || route().page === 'discover') { fsLoad(); }
        if (!sock) { connect(); }
      }
    } catch (error) {
      var changed = !computerError || computerError !== error.message;
      computerConnected = false;
      computerError = error.message;
      PDControl.close();
      if (changed) { renderMain(); }
    }
    renderDeviceTrigger();
  }

  function loadHost() {
    return api('GET', '/admin/api/state').then(function (s) {
      localHost = s;
      if (!computerId) { updateFilePhones(s.devices); }
      renderDeviceTrigger();
      checkRequests(s);
      // 配对成功（新手机已授权）后自动退出扫码界面
      if ((route().page === 'pair' || pairInfo) && hasNewPairedPhone(s.devices)) {
        finishPair();
      }
      if (computerId) { return; }
      host = s;
      var r = route();
      if (r.page === 'settings') { refreshSettings(r.section); }
      if (r.page === 'chat') { renderHead(); }
      // 文件页左侧的工作区列表有变化时刷新
      var sig = JSON.stringify((s.workspaces || []).map(function (w) { return [w.id, w.name, w.rootPath]; }));
      if ((r.page === 'phone' || r.page === 'discover') && sig !== wsSig) { wsSig = sig; renderList(); } else { wsSig = sig; }
      if (!document.getElementById('rail') && r.page !== 'pair') { render(); }
      syncControlBanner();
    }).catch(function () {});
  }

  /** checkRequests：有手机请求配对时弹窗确认 */
  function checkRequests(state) {
    (state.pending || []).forEach(function (req) {
      if (shownRequests[req.id]) { return; }
      shownRequests[req.id] = true;
      modal(pdT('配对请求'), '<div style="display:flex;gap:12px;align-items:center">' + avatarHtml('phone') +
        pdH('<div>是否允许「') + esc(req.name) + pdH('」配对？<div class="pd-muted" style="font-size:0.75rem">允许后这台设备可以访问文件并控制 AI 编程工具</div></div></div>'),
        '<button class="pd-btn" data-act="req" data-id="' + esc(req.id) + pdH('" data-allow="0">拒绝</button><button class="pd-btn pd-btn-primary" data-act="req" data-id="') + esc(req.id) + pdH('" data-allow="1">允许</button>'));
    });
  }

  /* ---------- 事件 ---------- */
  document.addEventListener('click', function (e) {
    if (e.target.classList.contains('pd-device-overlay')) { closeModal(); return; }
    var mi = e.target.closest('[data-menu]');
    if (mi) {
      var r0 = menuResolve;
      menuResolve = null;
      closeMenu();
      if (r0) { r0(mi.dataset.menu); }
      return;
    }
    if (e.target.closest('.pd-subbtn')) { return; }
    closeMenu();
    var t = e.target.closest('[data-back],[data-go],[data-act]');
    if (!t) { return; }
    if (t.dataset.back) { goBack(t.dataset.back); return; }
    if (t.dataset.go) {
      if (t.dataset.go === 'discover') { openFiles(); return; }
      if (computerId && /^(?:me|settings|pair)(?:\/|$)/.test(t.dataset.go)) { location.href = computerURL('', t.dataset.go); return; }
      if (t.dataset.go.indexOf('doc/') === 0) { closeModal(); }
      if (t.dataset.go === 'phone') { openFiles(); return; }
      location.hash = t.dataset.go;
      return;
    }
    var act = t.dataset.act, id = t.dataset.id, sid = route().sid;
    if (documentAction(act, t)) { return; }
    switch (act) {
      case 'devices-open':
        openDevicePicker(t);
        if (computerId) { api('GET', phonesBase()).then(updateFilePhones).catch(function () {}); }
        break;
      case 'device-choose': {
        closeModal();
        if (t.hasAttribute('data-phone-owner')) {
          var owner = t.dataset.phoneOwner || '';
          save('pd.fileSource', { kind: 'phone', id: id, owner: owner });
          if (owner !== computerId) { location.href = computerURL(owner, 'chat'); }
          else if (route().page !== 'chat') { location.hash = 'chat'; }
        } else if (id !== computerId || route().phone) {
          try { localStorage.setItem('pd.fileComputer', id || ''); } catch (_) {}
          try { localStorage.removeItem('pd.fileSource'); } catch (_) {}
          location.href = computerURL(id, 'chat');
        }
        break;
      }
      case 'doc-toggle-nav':
        docCollapsed = !docCollapsed;
        save('pd.docCollapsed', docCollapsed);
        syncShellClass();
        renderDocument(route());
        break;
      case 'pair-quick':
        closeModal();
        location.hash = 'pair';
        break;
      case 'win-mode':
        winMode = isPhoneLayout() ? 'desktop' : 'phone';
        winTransitionUntil = Date.now() + 500;
        if (typeof window.pdWinSetMode === 'function') {
          window.pdWinSetMode(winMode);
          try { sessionStorage.setItem('pd.winMode', winMode); } catch (_) {}
        }
        syncShellClass();
        renderWindowTools();
        renderRail();
        renderList();
        renderMain();
        break;
      case 'win-top':
        winTop = !winTop;
        if (typeof window.pdWinSetTop === 'function') { window.pdWinSetTop(winTop); }
        else { toast(pdT('仅桌面窗口支持置顶')); }
        renderWindowTools();
        break;
      case 'opacity-reset':
        applyWinOpacity(100);
        break;
      case 'font-scale-step':
        applyFontScale(fontScale + (parseInt(t.dataset.d, 10) || 0));
        break;
      case 'font-scale-set':
        applyFontScale(parseInt(t.dataset.val, 10) || 100);
        break;
      case 'font-scale-reset':
        applyFontScale(100);
        break;
      case 'fs-back-chat':
        ph.from = '';
        ph.picked = false;
        location.hash = 'chat';
        break;
      case 'fs-phone-list':
        ph.picked = false;
        syncShellClass();
        renderList();
        renderMain();
        break;
      case 'history-menu': {
        var rhm = t.getBoundingClientRect();
        popMenu(rhm.left, rhm.bottom + 6, [
          '#' + pdT('整理历史会话'),
          ['g:recent', pdT('按更新时间'), false, historyGroup === 'recent' ? 'check' : 'blank'],
          ['g:project', pdT('按项目分组'), false, historyGroup === 'project' ? 'check' : 'blank'],
          ['g:day', pdT('按天分组'), false, historyGroup === 'day' ? 'check' : 'blank'],
          '-',
          '#' + pdT('排序方式'),
          ['o:newest', pdT('最新在前'), false, !oldestFirst ? 'check' : 'blank'],
          ['o:oldest', pdT('最早在前'), false, oldestFirst ? 'check' : 'blank']
        ]).then(function (pick) {
          if (!pick) { return; }
          if (pick.indexOf('g:') === 0) {
            historyGroup = pick.slice(2);
            save('pd.historyGroup', historyGroup);
            renderList();
          } else if (pick === 'o:newest' || pick === 'o:oldest') {
            oldestFirst = pick === 'o:oldest';
            save('pd.oldestFirst', oldestFirst);
            renderList();
          }
        });
        break;
      }
      case 'annopage-reload': loadAnnotationPage(true); break;
      case 'annopage-generate': generateAnnotationPage(!!(annoPage && annoPage.items.length)); break;
      case 'annopage-answer': answerAnnotationPageItem(t.dataset.id || ''); break;
      case 'document-ai-import': chooseDocumentProvider(); break;
      case 'document-ai-save': saveDocumentAI(t); break;
      case 'anno-density': {
        var acDen = annoDraftFromDom();
        acDen.density = t.dataset.density || 'high';
        refreshAnnoSettings();
        break;
      }
      case 'anno-mode-reset': {
        var acReset = annoDraftFromDom();
        var defaults = defaultAnnoModes();
        var curId = acReset.activeModeId;
        var defMode = defaults.filter(function (m) { return m.id === curId; })[0] || defaults[0];
        acReset.modes = acReset.modes.map(function (m) {
          return m.id === curId ? { id: m.id, name: m.name, prompt: defMode.prompt, builtIn: !!m.builtIn } : m;
        });
        refreshAnnoSettings();
        toast(pdT('已重置为初始提示词'));
        break;
      }
      case 'anno-mode-new': annoDraftFromDom(); openAnnoModeEditor(); break;
      case 'anno-mode-del': {
        var acDel = annoDraftFromDom();
        var delMode = acDel.modes.filter(function (m) { return m.id === acDel.activeModeId; })[0];
        if (!delMode || delMode.builtIn) { break; }
        confirmBox(pdT('删除这个侧重模式？'), esc(delMode.name), pdT('删除'), function () {
          annoDraft.modes = annoDraft.modes.filter(function (m) { return m.id !== delMode.id; });
          if (!annoDraft.modes.length) { annoDraft.modes = defaultAnnoModes(); }
          annoDraft.activeModeId = annoDraft.modes[0].id;
          refreshAnnoSettings();
        });
        break;
      }
      case 'anno-save': saveAnnotationSettings(t); break;
      case 'doc-ai-prompt-reset': {
        var sp = document.getElementById('doc-ai-system-prompt');
        if (sp) { sp.value = ''; }
        break;
      }
      case 'doc-ai-prompt-as-preset': {
        var spv = ((document.getElementById('doc-ai-system-prompt') || {}).value || '').trim();
        if (!spv) { toast(pdT('请先填写系统提示词内容')); break; }
        openDocPresetEditor(null, spv);
        break;
      }
      case 'doc-ai-preset-new': openDocPresetEditor(null, ''); break;
      case 'doc-ai-preset-use': {
        var used = docPromptPresets().filter(function (p) { return p.id === id; })[0];
        var spBox = document.getElementById('doc-ai-system-prompt');
        if (used && spBox) { spBox.value = used.prompt; toast(pdT('已填入预设，点击「保存」生效')); }
        break;
      }
      case 'doc-ai-preset-edit': {
        var ed = docPromptPresets().filter(function (p) { return p.id === id; })[0];
        if (ed) { openDocPresetEditor(ed); }
        break;
      }
      case 'doc-ai-preset-del': {
        var targetP = docPromptPresets().filter(function (p) { return p.id === id; })[0];
        if (!targetP) { break; }
        confirmBox(pdT('删除这条预设？'), esc(targetP.name), pdT('删除'), function () {
          var nextList = docPromptPresets().filter(function (p) { return p.id !== id; });
          saveDocPromptPresets(nextList).then(function () {
            toast(pdT('已删除'));
            if (route().section === 'documentAI') { renderMain(); }
          }).catch(function (er) { toast(er.message); });
        });
        break;
      }
      case 'modal-close':
        if (t.classList.contains('pd-scrim') && e.target !== t) { return; }
        closeModal();
        break;
      case 'sel-start': selMode = true; selected = {}; renderList(); break;
      case 'sel-cancel': selMode = false; selected = {}; renderList(); break;
      case 'sel-toggle':
        if (selected[id]) { delete selected[id]; } else { selected[id] = true; }
        renderList();
        break;
      case 'sel-all':
        var vis = visibleSessions();
        selected = Object.keys(selected).length === vis.length ? {} : vis.reduce(function (m, x) { m[x.id] = true; return m; }, {});
        renderList();
        break;
      case 'sel-delete':
        var ids = Object.keys(selected);
        if (!ids.length) { break; }
        confirmBox(pdT('删除 ') + ids.length + pdT(' 个聊天'), pdT('删除后会在电脑和手机上一起移除这条聊天记录。'), pdT('删除'), function () {
          Promise.all(ids.map(function (x) {
            return api('POST', P + '/api/sessions/' + encodeURIComponent(x) + '/hide').catch(function () {});
          })).then(function () {
            ids.forEach(hideSession);
            selMode = false;
            selected = {};
            if (ids.indexOf(route().sid) >= 0) { location.hash = 'chat'; }
            renderList();
            renderRail();
            toast(pdT('已删除'));
          });
        });
        break;
      case 'pair': startPair(); break;
      case 'discover-screenshot':
        api('POST', P + '/api/screenshot').then(function () { toast(pdT('已截屏')); }).catch(function (error) { toast(error.message); });
        break;
      case 'computer-retry': loadRemoteHost(); break;
      case 'computer-invite': showComputerInvite(); break;
      case 'computer-connect': showComputerConnect(); break;
      case 'computer-forget':
        confirmBox(pdT('移除'), esc(t.dataset.name), pdT('移除'), function () {
          api('DELETE', '/admin/api/computers/' + encodeURIComponent(id)).then(loadHost).catch(function (error) { toast(error.message); });
        });
        break;
      case 'pair-refresh': startPair(); break;
      case 'pair-close':
        if (t.classList.contains('pd-scrim') && e.target !== t) { return; }
        closePair();
        break;
      case 'req':
        api('POST', '/admin/api/pair/' + encodeURIComponent(id), { allow: t.dataset.allow === '1' }).then(function () {
          closeModal();
          toast(t.dataset.allow === '1' ? pdT('已允许配对') : pdT('已拒绝'));
          if (t.dataset.allow === '1') {
            if (pairInfo || route().page === 'pair') {
              finishPair();
            } else {
              clearInterval(pairTimer);
              pairInfo = null;
            }
          }
          setTimeout(loadHost, 600);
        }).catch(function (er) { closeModal(); toast(er.message); });
        break;
      // 聊天
      case 'send': send(); break;
      case 'attach': document.getElementById('file-any').click(); break;
      case 'attach-image': document.getElementById('file-img').click(); break;
      case 'unpend': pending.splice(+t.dataset.i, 1); renderPending(); break;
      case 'interrupt':
        confirmBox(pdT('确认打断当前执行？'), pdT('打断后当前正在执行的操作会立即停止，尚未执行的排队请求也会被清空。'), pdT('确认打断'), function () {
          api('POST', P + '/api/sessions/' + encodeURIComponent(sid) + '/interrupt').then(function () { toast(pdT('已打断')); }).catch(function (er) { toast(er.message); });
        });
        break;
      case 'q-force':
        confirmBox(pdT('立即优先执行这条请求？'), pdT('这会打断当前正在进行的任务，并立即开始处理你选中的这条排队请求；其余排队请求仍会保留。'), pdT('强制提交'), function () {
          api('POST', P + '/api/sessions/' + encodeURIComponent(sid) + '/queue/' + encodeURIComponent(t.dataset.cid) + '/force')
            .then(function () { toast(pdT('已切换为优先执行')); })
            .catch(function (er) { toast(er.message); });
        });
        break;
      case 'q-edit':
        modal(pdT('编辑排队请求'),
          '<div class="pd-field"><label for="q-edit-txt">' + esc(pdT('请求内容')) + '</label>' +
          '<textarea class="pd-input" id="q-edit-txt" rows="4">' + esc(t.dataset.text || '') + '</textarea></div>',
          pdH('<button class="pd-btn" data-act="modal-close">取消</button><button class="pd-btn pd-btn-primary" id="q-edit-save">保存</button>'));
        document.getElementById('q-edit-save').onclick = function () {
          var next = (document.getElementById('q-edit-txt').value || '').trim();
          if (!next) { toast(pdT('请求内容不能为空')); return; }
          closeModal();
          api('PATCH', P + '/api/sessions/' + encodeURIComponent(sid) + '/queue/' + encodeURIComponent(t.dataset.cid), { text: next })
            .then(function () { toast(pdT('已更新排队请求')); })
            .catch(function (er) { toast(er.message); });
        };
        break;
      case 'q-cancel':
        api('DELETE', P + '/api/sessions/' + encodeURIComponent(sid) + '/queue/' + encodeURIComponent(t.dataset.cid))
          .then(function () { toast(pdT('已撤销排队请求')); })
          .catch(function (er) { toast(er.message); });
        break;
      case 'retry':
        api('POST', P + '/api/sessions/' + encodeURIComponent(sid) + '/retry').catch(function (er) { toast(er.message); });
        break;
      case 'load-earlier':
        loadEarlierLog(sid);
        break;
      case 'decide':
        api('POST', P + '/api/approvals/' + encodeURIComponent(id), { action: t.dataset.action }).catch(function (er) { toast(er.message); });
        break;
      case 'save-img':
        saveImage(t);
        break;
      case 'mm-zoom':
        mermaidStep(t.closest('.pd-code'), t.dataset.d);
        break;
      case 'copy-code':
        copyText(t.closest('.pd-code').querySelector('code').textContent);
        break;
      case 'wrap-code': {
        var codeBox = t.closest('.pd-code');
        if (codeBox) {
          var wrapped = codeBox.classList.toggle('wrap');
          t.classList.toggle('active', wrapped);
          t.innerHTML = icon(wrapped ? 'wrap-text' : 'text-align-start', 14);
          var wrapTip = pdT(wrapped ? '不换行' : '自动换行');
          t.title = wrapTip;
          t.setAttribute('aria-label', wrapTip);
        }
        break;
      }
      case 'preview-html':
        openHtmlPreview(pdT('HTML 实时渲染'), t.closest('.pd-code').querySelector('code').textContent);
        break;
      case 'md-img-align': {
        var imgWrap = t.closest('.pd-md-img');
        var align = t.dataset.align;
        if (imgWrap && (align === 'left' || align === 'center' || align === 'right')) {
          imgWrap.dataset.align = align;
          imgWrap.querySelectorAll('[data-act="md-img-align"]').forEach(function (b) {
            b.classList.toggle('active', b.dataset.align === align);
          });
          saveMdImgPref(imgWrap.dataset.imgKey, { a: align });
        }
        break;
      }
      case 'md-img-size': {
        var swrap = t.closest('.pd-md-img');
        var sbox = swrap && swrap.querySelector('.pd-md-img-box');
        if (swrap && sbox) {
          var curW = sbox.style.width ? parseFloat(sbox.style.width) : Math.round((sbox.clientWidth / Math.max(1, swrap.clientWidth)) * 100);
          var nextW = Math.max(20, Math.min(100, Math.round((curW || 100) + (parseInt(t.dataset.d, 10) || 0))));
          sbox.style.width = nextW + '%';
          var resetBtn = swrap.querySelector('[data-act="md-img-reset"]');
          if (resetBtn) { resetBtn.textContent = nextW + '%'; }
          saveMdImgPref(swrap.dataset.imgKey, { w: nextW });
        }
        break;
      }
      case 'md-img-reset': {
        var rwrap = t.closest('.pd-md-img');
        var rbox = rwrap && rwrap.querySelector('.pd-md-img-box');
        if (rwrap && rbox) {
          rbox.style.width = '';
          t.textContent = pdT('自适应');
          saveMdImgPref(rwrap.dataset.imgKey, { w: null });
        }
        break;
      }
      case 'md-img-zoom': {
        var zwrap = t.closest('.pd-md-img');
        var zimg = zwrap && zwrap.querySelector('img');
        if (zimg && zimg.src) {
          imagePreview(zwrap.dataset.imgName || zimg.alt || pdT('图片'), zimg.src);
        }
        break;
      }
      case 'preview':
        imagePreview(t.dataset.name, assistantFileURL(t.dataset.seq),
          '<button class="pd-btn" data-act="file-open" data-seq="' + t.dataset.seq + '">' + icon('external-link', 16) + pdH('打开</button>') +
          '<button class="pd-btn" data-act="file-reveal" data-seq="' + t.dataset.seq + '">' + icon('folder-open', 16) + pdH('显示</button>'), t.dataset.seq);
        break;
      case 'diff-open':
        if (computerId) {
          var remoteSession = session(sid);
          var remoteWorkspace = remoteSession && wsById(remoteSession.workspaceId);
          var remotePath = (t.dataset.abs || '').replace(/\\/g, '/');
          var remoteRoot = remoteWorkspace ? remoteWorkspace.rootPath.replace(/\\/g, '/').replace(/\/$/, '') + '/' : '';
          var within = remoteRoot && (host.host.os === 'windows' ? remotePath.toLowerCase().indexOf(remoteRoot.toLowerCase()) === 0 : remotePath.indexOf(remoteRoot) === 0);
          if (within) { location.hash = documentURL(remoteWorkspace.id, remotePath.slice(remoteRoot.length)); }
          else { toast(pdT('文件不在当前工作区')); }
          break;
        }
        if (isImage(t.dataset.abs)) {
          imagePreview(t.dataset.abs.split(/[\\/]/).pop(), '/admin/api/local-file?path=' + encodeURIComponent(t.dataset.abs),
            '<button class="pd-btn" data-act="diff-open-app" data-abs="' + esc(t.dataset.abs) + '">' + icon('external-link', 16) + pdH('打开</button>') +
            '<button class="pd-btn" data-act="diff-reveal" data-abs="' + esc(t.dataset.abs) + '">' + icon('folder-open', 16) + pdH('显示</button>'));
          break;
        }
      case 'diff-open-app':
        if (computerId) { break; }
        api('POST', '/admin/api/open', { which: 'abs', path: t.dataset.abs }).catch(function (er) { toast(er.message); });
        break;
      case 'diff-reveal':
        if (computerId) { break; }
        api('POST', '/admin/api/open', { which: 'abs', path: t.dataset.gone === '1' ? t.dataset.abs.replace(/[\\/][^\\/]*$/, '') : t.dataset.abs, reveal: t.dataset.gone !== '1' }).catch(function (er) { toast(er.message); });
        break;
      case 'relay-accept':
        toast(pdT('正在接收…'));
        api('POST', '/admin/api/assistant/relays/' + encodeURIComponent(id) + '/accept')
          .then(function () { toast(pdT('已接收')); return loadLog('assistant'); })
          .then(function () { if (route().sid === 'assistant') scheduleChat(); })
          .catch(function (er) { toast(er.message); });
        break;
      case 'relay-ignore':
        api('POST', '/admin/api/assistant/relays/' + encodeURIComponent(id) + '/ignore')
          .then(function () { toast(pdT('已忽略')); })
          .catch(function (er) { toast(er.message); });
        break;
      case 'file-open':
      case 'file-reveal':
        if (computerId) {
          var fileLink = document.createElement('a');
          fileLink.href = assistantFileURL(t.dataset.seq) + '&dl=1';
          fileLink.download = '';
          fileLink.click();
          break;
        }
        api('POST', '/admin/api/assistant/open', { seq: +t.dataset.seq, reveal: act === 'file-reveal' }).catch(function (er) { toast(er.message); });
        break;
      case 'cmd': pickCmd(t.dataset.cmd); break;
      case 'head-model':
        var rm = t.getBoundingClientRect(), sm = session(sid);
        var mopts = [['model', pdT('切换模型'), false, 'cpu']];
        if (sm && isAgent(sm)) { mopts.push(['provider', pdT('模型供应商'), false, 'server']); }
        popMenu(rm.right - 170, rm.bottom + 4, mopts).then(function (k) {
          if (k === 'model') { chooseModel(sm); } else if (k === 'provider') { chooseProvider(sm); }
        });
        break;
      case 'head-skills': skillsModal(session(sid)); break;
      case 'head-mute':
        var su = session(sid);
        if (su) { patchSession(su, { muted: !su.muted }, su.muted ? pdT('已打开提醒') : pdT('已关闭提醒')); }
        break;
      case 'model-pick':
        closeModal();
        patchSession(session(sid), { model: t.dataset.model }, t.dataset.model ? pdT('已切换到 ') + t.dataset.model : pdT('已恢复默认模型'));
        break;
      case 'model-custom':
        var mc = document.getElementById('model-custom').value.trim();
        if (!mc) { toast(pdT('请填写模型名称')); break; }
        closeModal();
        patchSession(session(sid), { model: mc }, pdT('已切换到 ') + mc);
        break;
      case 'provider-pick':
        closeModal();
        var pv = t.querySelector('div');
        if (id) { providerNames[id] = pv ? pv.firstChild.textContent.trim() : ''; }
        patchSession(session(sid), { provider: id || '' }, id ? pdT('已切换供应商') : pdT('已改为跟随电脑当前设置'));
        break;
      case 'skill-view':
        var sv = session(sid), kv = skillList.filter(function (x) { return x.path === t.dataset.path; })[0];
        if (!sv || !kv) { break; }
        api('GET', P + '/api/agents/' + sv.kind + '/skill?session=' + encodeURIComponent(sv.id) + '&path=' + encodeURIComponent(kv.path)).then(function (r) {
          modal(kv.name, '<div class="pd-path" style="margin-bottom:8px">' + esc(kv.path) + '</div><div class="pd-md pd-skill-md">' + md(String(r.text || '').replace(/^---\n[\s\S]*?\n---\n/, '')) + '</div>',
            pdH('<button class="pd-btn" data-act="skills-back">返回</button>'));
        }).catch(function (er) { toast(er.message); });
        break;
      case 'skills-back': renderSkills(session(sid)); break;
      case 'unskill':
        (chosenSkills[sid] || []).splice(+t.dataset.i, 1);
        renderChosen();
        break;
      case 'toggle-user-msg':
        var uk = t.dataset.key;
        if (uk) { openMsgKeys[uk] = !openMsgKeys[uk]; renderMsgs(false); }
        break;
      case 'msg-copy': {
        var mSeq = +t.dataset.seq;
        var mKey = t.dataset.mkey || '';
        var copyTarget = mKey && mKey.indexOf('m:') === 0 ? findStreamItem(sid, mKey) : null;
        var copyStr = copyTarget ? (copyTarget.text || '') : itemText(sid, mSeq);
        if (copyStr) {
          copyText(copyStr);
          t.classList.add('copied');
          t.innerHTML = icon('check', 13) + '<span>' + esc(pdT('已复制')) + '</span>';
          setTimeout(function () {
            if (!t.isConnected) { return; }
            t.classList.remove('copied');
            t.innerHTML = icon('copy', 13) + '<span>' + esc(pdT('复制')) + '</span>';
          }, 1400);
        }
        break;
      }
      case 'msg-raw': {
        var rKey = t.dataset.mkey || ('seq:' + t.dataset.seq);
        rawMsgKeys[rKey] = !rawMsgKeys[rKey];
        renderMsgs(false);
        break;
      }
      case 'msg-del': {
        var delSeq = +t.dataset.seq;
        var delSid = route().sid;
        var delLg = logs[delSid];
        var delSess = session(delSid);
        var delItem = delLg ? buildItems(delLg.events, delSess ? delSess.state : '').filter(function (x) { return x.seq === delSeq; })[0] : null;
        if (!delItem) { break; }
        var delSeqs = (delItem.seqs && delItem.seqs.length) ? delItem.seqs.slice() : [delSeq];
        confirmBox(pdT('删除这条消息？'), pdT('删除后会在所有设备上移除这条消息。'), pdT('删除'), function () {
          api('POST', P + '/api/sessions/' + encodeURIComponent(delSid) + '/events/delete', { seqs: delSeqs }).then(function () {
            if (delLg) { delLg.events = delLg.events.filter(function (ev) { return delSeqs.indexOf(ev.seq) < 0; }); scheduleLogSnap(delSid, true); }
            if (route().page === 'chat' && route().sid === delSid) { renderMsgs(false); }
            toast(pdT('已删除'));
          }).catch(function (er) { toast((er && er.message) || pdT('删除失败')); });
        });
        break;
      }
      case 'review-mode':
        var nextMode = t.dataset.mode || 'inspector';
        reviewState.paneMode = nextMode;
        if (nextMode !== 'preview') { reviewState.customHtml = null; }
        if (nextMode === 'diff') {
          if (!reviewState.files.length && !reviewState.rounds.length) { loadReviewOverview(sid, true); }
        } else if (nextMode === 'preview') {
          loadBrowserDiscover(sid);
        } else if (nextMode === 'files') {
          loadReviewWorkspaceFiles(sid, reviewState.wsPath || '.');
        }
        renderReviewPane();
        break;
      case 'compact-session':
        if (!sid) { break; }
        api('POST', P + '/api/sessions/' + encodeURIComponent(sid) + '/messages', { text: '/compact' }).then(function () {
          toast(pdT('已发送压缩上下文指令'));
        }).catch(function (er) { toast(er.message); });
        break;
      case 'insp-ws-dir':
        loadReviewWorkspaceFiles(sid, t.dataset.path || '.');
        break;
      case 'insp-ws-file':
        var ssWs = session(sid);
        if (ssWs && ssWs.workspaceId) { location.hash = documentURL(ssWs.workspaceId, t.dataset.path || ''); }
        break;
      case 'insp-ws-html':
        var ssHtml = session(sid);
        if (ssHtml && ssHtml.workspaceId && t.dataset.path) {
          openWorkspaceFilePreview(ssHtml.workspaceId, t.dataset.path, (t.dataset.path || '').split('/').pop());
        }
        break;
      case 'insp-open-mem':
        if (t.dataset.path) { api('POST', '/admin/api/open', { which: 'abs', path: t.dataset.path }).catch(function (er) { toast(er.message); }); }
        break;
      case 'insp-open-term':
        var stTerm = session(sid);
        if (stTerm && stTerm.workspaceId) {
          api('POST', P + '/api/sessions', { kind: 'terminal', workspaceId: stTerm.workspaceId, cwd: stTerm.cwd || '.' }).then(function (s2) {
            sessions.push(s2);
            location.hash = 'chat/' + encodeURIComponent(s2.id);
          }).catch(function (er) { toast(er.message); });
        }
        break;
      case 'external-pick': importExternal(externalList[+t.dataset.i]); break;
      case 'diff-ref': diffModal(sid, t.dataset.ref, t.dataset.path); break;
      case 'diff-html':
        var dhSid = sid, dhSession = session(dhSid) || {};
        if (dhSession.workspaceId && t.dataset.path) {
          openWorkspaceFilePreview(dhSession.workspaceId, t.dataset.path, (t.dataset.path || '').split('/').pop(), dhSession.cwd);
        } else {
          openReviewPanel(dhSid, { paneMode: 'preview', path: t.dataset.path, ref: t.dataset.ref || '', tab: 'preview', mode: t.dataset.ref ? 'round' : 'all' });
        }
        break;
      case 'open-inspector':
        if (reviewState.open && reviewState.sid === sid && reviewState.paneMode === 'inspector') { closeReviewPanel(false); }
        else { openReviewPanel(sid, { paneMode: 'inspector' }); }
        break;
      case 'open-diff':
        if (reviewState.open && reviewState.sid === sid && reviewState.paneMode === 'diff') { closeReviewPanel(false); }
        else { openReviewPanel(sid, { paneMode: 'diff' }); }
        break;
      case 'open-browser':
        if (reviewState.open && reviewState.sid === sid && reviewState.paneMode === 'preview') { closeReviewPanel(false); }
        else {
          openReviewPanel(sid, { paneMode: 'preview' });
          loadBrowserDiscover(sid);
        }
        break;
      case 'toggle-review':
        if (reviewState.open && reviewState.sid === sid && !reviewState.customHtml) { closeReviewPanel(false); }
        else { openReviewPanel(sid, { keepMode: true }); }
        break;
      case 'review-close': closeReviewPanel(false); break;
      case 'review-refresh':
        if (reviewState.sid) {
          loadInspectorData(reviewState.sid, true);
          if (reviewState.paneMode === 'preview') { loadBrowserDiscover(reviewState.sid); }
          else if (reviewState.paneMode === 'diff') { loadReviewOverview(reviewState.sid, true); }
          else if (reviewState.paneMode === 'files') { loadReviewWorkspaceFiles(reviewState.sid, reviewState.wsPath || '.'); }
        }
        break;
      case 'br-tab':
        browserState.activeId = t.dataset.id;
        renderBrowserUI();
        break;
      case 'br-close-tab':
        e.stopPropagation();
        browserState.tabs = browserState.tabs.filter(function (x) { return x.id !== t.dataset.id; });
        if (!browserState.tabs.length) { browserAddTab({ kind: 'start', title: pdT('起始页') }); }
        else if (browserState.activeId === t.dataset.id) { browserState.activeId = browserState.tabs[browserState.tabs.length - 1].id; }
        renderBrowserUI();
        break;
      case 'br-new-tab':
        browserAddTab({ kind: 'start', title: pdT('新标签页') });
        renderBrowserUI();
        loadBrowserDiscover(reviewState.sid || sid || '');
        break;
      case 'br-go':
        var uInp = (t.closest('.pd-browser-wrap') || document).querySelector('#pd-browser-url');
        if (uInp) { browserOpenUrl(uInp.value, '', true); }
        break;
      case 'br-search-go':
        var sInp = (t.closest('.pd-browser-wrap') || document).querySelector('#pd-browser-search');
        if (sInp && sInp.value.trim()) { browserOpenUrl(sInp.value, '', true); }
        break;
      case 'br-open-port':
        browserOpenPort(parseInt(t.dataset.port, 10), t.dataset.title || '', '', false);
        break;
      case 'br-open-ws':
        browserOpenWsFile(t.dataset.ws, t.dataset.path, t.dataset.kind || 'html', t.dataset.title || '');
        break;
      case 'br-start-proj':
        browserStartProject(+t.dataset.i);
        break;
      case 'br-stop-dev':
        api('POST', P + '/api/preview/dev/stop', { id: t.dataset.id }).then(function () {
          loadBrowserDiscover(reviewState.sid || sid || '');
          toast(pdT('已停止服务'));
        }).catch(function (er) { toast(er.message); });
        break;
      case 'br-viewport':
        browserState.viewport = browserState.viewport === 'android' ? 'desktop' : 'android';
        renderBrowserUI();
        break;
      case 'br-back':
        var bf = (t.closest('.pd-browser-wrap') || document).querySelector('iframe.pd-html-frame');
        try { if (bf && bf.contentWindow) { bf.contentWindow.history.back(); } } catch (errBack) {}
        break;
      case 'br-reload':
        var bc = browserActiveTab();
        if (bc && bc.kind === 'start') { loadBrowserDiscover(reviewState.sid || sid || ''); break; }
        var rf = (t.closest('.pd-browser-wrap') || document).querySelector('iframe.pd-html-frame');
        if (rf) {
          if (rf.src) { rf.src = rf.src; }
          else if (rf.srcdoc) { rf.srcdoc = rf.srcdoc; }
        }
        break;
      case 'br-paste':
        modal(pdT('粘贴渲染 HTML / SVG / Mermaid'),
          '<textarea id="br-paste-txt" class="pd-input pd-mono" style="width:100%;height:200px;padding:8px" placeholder="' + esc(pdT('支持 <!doctype html>、<svg> 或 Mermaid 代码')) + '"></textarea>',
          pdH('<button class="pd-btn" data-act="modal-close">取消</button><button class="pd-btn pd-btn-primary" data-act="br-paste-ok">渲染</button>'));
        break;
      case 'br-paste-ok':
        var ptxt = (document.getElementById('br-paste-txt') || {}).value || '';
        if (!ptxt.trim()) { toast(pdT('内容不能为空')); break; }
        closeModal();
        openHtmlPreview('', ptxt);
        break;
      case 'br-modal-close':
        browserState.fullscreen = false;
        closeModal();
        browserReset();
        break;
      case 'review-wrap': reviewState.wrap = !reviewState.wrap; renderReviewPane(); break;
      case 'review-tab': reviewState.viewTab = t.dataset.tab || 'diff'; renderReviewPane(); break;
      case 'review-file':
        reviewState.activePath = t.dataset.path || '';
        reviewState.activeRef = t.dataset.ref || '';
        loadReviewDetail(reviewState.sid, reviewState.activePath, reviewState.activeRef);
        break;
      case 'diff-expand-gap':
        reviewState.expandedGaps[t.dataset.gap] = true;
        renderReviewPane();
        break;
      case 'diff-expand-all':
        reviewState.showAll = !reviewState.showAll;
        renderReviewPane();
        break;
      case 'review-fullscreen':
        openBrowserModal();
        break;
      case 'notify-random':
        var nt = document.getElementById('ntopic'), nk = document.getElementById('nkind');
        if (nk && !nk.value) { nk.value = 'ntfy'; }
        if (nt) { nt.value = 'pocketdesk-' + Array.prototype.map.call(crypto.getRandomValues(new Uint8Array(9)), function (b) { return (b % 36).toString(36); }).join(''); }
        break;
      case 'notify-test':
        api('POST', '/admin/api/notify/test', { kind: document.getElementById('nkind').value, url: document.getElementById('nurl').value.trim(), topic: document.getElementById('ntopic').value.trim() })
          .then(function () { toast(pdT('已发出，请看手机是否收到')); }).catch(function (er) { toast(er.message); });
        break;
      case 'chat-more':
        var rect = t.getBoundingClientRect(), s = session(sid);
        var more = [['copy-all', pdT('复制全部对话'), false, 'copy'], ['pin', s && s.pinned ? pdT('取消置顶') : pdT('置顶聊天'), false, 'pin']];
        if (s && isAgent(s)) { more.push(['mute', s.muted ? pdT('打开提醒') : pdT('关闭提醒'), false, s.muted ? 'bell' : 'bell-off']); }
        if (s && s.kind === 'ai') { more.push(['ai-assistant', pdT('AI 助手设置'), false, 'sparkles']); }
        if (s && s.kind === 'assistant') { more.push(['clear-assistant', pdT('清空传输历史'), true, 'trash']); }
        more.push('-', ['delete', pdT('删除聊天'), true, 'trash']);
        popMenu(rect.right - 170, rect.bottom + 4, more).then(function (k) { chatMenu(k, sid); });
        break;
      case 'new':
        var rc = t.getBoundingClientRect();
        PDX.newMenu(rc.left, rc.bottom + 4).then(function (k) {
          if (k === 'pair') { startPair(); } else if (k === 'assistant') { openAssistant(); } else if (k === 'resume') { externalModal(); }
        });
        break;
      case 'agent':
        var kind = t.dataset.kind, ra = t.getBoundingClientRect();
        var recent = sessions.filter(function (s) { return s.kind === kind && !hiddenSess[s.id]; }).sort(function (a, b) { return (b.updatedAt || 0) - (a.updatedAt || 0); }).slice(0, 5);
        var opts = recent.map(function (s) { return ['open:' + s.id, title(s), false, 'message-circle']; });
        if (opts.length) { opts.push('-'); }
        opts.push(['new', pdT('新建 ') + AGENT[kind] + pdT(' 会话'), false, 'plus']);
        popMenu(ra.left, ra.bottom + 4, opts).then(function (k) {
          if (!k) { return; }
          if (k.indexOf('open:') === 0) { unhideSession(k.slice(5)); location.hash = 'chat/' + encodeURIComponent(k.slice(5)); return; }
          newSession(kind);
        });
        break;
      case 'remote-download':
        api('POST', '/admin/api/remote/download').then(function () { toast(pdT('已在浏览器打开 Tailscale 官方下载页')); }).catch(function (er) { toast(er.message); });
        break;
      case 'clash-script':
        api('GET', '/admin/api/remote/clash-script').then(function (r) {
          modal(pdT('Clash 分流脚本'), pdH('<div class="pd-muted" style="font-size:0.75rem;margin-bottom:8px">1、只改脚本开头的「填写区」，填上住宅代理<br>2、Clash Verge：订阅页 →「全局扩展脚本」→ 整份粘贴 → 保存<br>3、订阅自己的「扩展脚本」保持为空，否则会覆盖这里的设置</div>') +
            '<textarea id="clash-text" class="pd-input pd-mono" readonly style="width:100%;height:280px;font-size:0.75rem">' + esc(r.script) + '</textarea>',
            pdH('<button class="pd-btn" data-act="modal-close">关闭</button><button class="pd-btn pd-btn-primary" data-act="clash-copy">复制</button>'));
        }).catch(function (er) { toast(er.message); });
        break;
      case 'clash-copy':
        var ta = document.getElementById('clash-text');
        if (ta) { copyText(ta.value); }
        break;
      case 'remote-check':
        loadHost().then(function () { toast(host && host.remote && host.remote.state === 'ready' ? pdT('已连通') : pdT('还没有检测到 Tailscale 地址')); });
        break;
      case 'ws-pick':
        Array.prototype.forEach.call(modalRoot.querySelectorAll('[data-act="ws-pick"]'), function (b) { b.classList.toggle('active', b === t); });
        break;
      case 'create':
        var pick = modalRoot.querySelector('[data-act="ws-pick"].active');
        api('POST', P + '/api/sessions', { kind: t.dataset.kind, workspaceId: pick.dataset.id, cwd: '.', autoApprove: t.dataset.auto === '1' }).then(function (s2) {
          closeModal();
          sessions.push(s2);
          location.hash = 'chat/' + encodeURIComponent(s2.id);
        }).catch(function (er) { toast(er.message); });
        break;
      // 文件
      case 'fs-pick':
        if (t.dataset.kind === 'phone' && route().phone !== id) { save('pd.fileSource', { kind: 'phone', id: id, owner: computerId || '' }); location.hash = 'phone/' + encodeURIComponent(id); break; }
        if (t.dataset.kind === 'phone') { save('pd.fileSource', { kind: 'phone', id: id, owner: computerId || '' }); }
        else { save('pd.fileSource', { kind: 'ws', id: id, owner: computerId || '' }); }
        var pickedWs = t.dataset.kind === 'ws' ? wsById(id) : null;
        ph.kind = t.dataset.kind; ph.ws = t.dataset.kind === 'ws' ? id : ''; ph.dev = t.dataset.kind === 'phone' ? id : ''; ph.path = (pickedWs && pickedWs.home) || ''; ph.startPath = (computerId && id !== 'computer') ? ph.path : ''; ph.entries = []; ph.error = ''; ph.picked = true;
        syncShellClass();
        fsLoad();
        break;
      case 'pin-dir-open':
        ph.kind = 'ws'; ph.ws = t.dataset.ws; ph.dev = ''; ph.path = t.dataset.path; ph.startPath = t.dataset.path; ph.entries = []; ph.error = ''; ph.from = 'chat'; ph.picked = true;
        location.hash = 'phone'; fsLoad();
        break;
      case 'fs-refresh': fsLoad(); break;
      case 'folder-agent-pick':
        folderAgentPicker(t.dataset.path || '.', t.dataset.ws || ph.ws, t.dataset.name || '');
        break;
      case 'folder-agent-start':
        createFolderAgentSession(t.dataset.kind, t.dataset.ws || ph.ws, t.dataset.path || '.', t.dataset.name || pdT('文件夹'));
        break;
      case 'phone-kick':
        var cur = (ph.phones || []).filter(function (p) { return p.id === ph.dev; })[0];
        if (cur) { kickPhone(cur.id, cur.name); }
        break;
      case 'fs-cd': ph.path = t.dataset.path; fsLoad(); break;
      case 'fs-open':
        if (t.dataset.dir === '1') { ph.path = t.dataset.path; fsLoad(); } else { fsOpen(t.dataset.path); }
        break;
      case 'fs-upload': document.getElementById('fs-file').click(); break;
      case 'fs-download': downloadWorkspaceFile(t.dataset.path); break;
      case 'fs-reveal':
        if (computerId) { downloadWorkspaceFile(t.dataset.path); break; }
        api('POST', '/admin/api/open', { which: 'wsfile', id: ph.ws, path: t.dataset.path, reveal: true }).catch(function (er) { toast(er.message); });
        break;
      case 'phone-fetch':
        if (computerId) { downloadWorkspaceFile(t.dataset.path); break; }
        toast(pdT('正在从手机取文件…'));
        api('POST', '/admin/api/phone/' + encodeURIComponent(ph.dev) + '/fetch', { path: t.dataset.path }).then(function (r) { toast(pdT('已存到 ') + r.path); }).catch(function (er) { toast(er.message); });
        break;
      case 'fs-mkdir':
        modal(pdT('新建文件夹'), pdH('<div class="pd-field"><label for="mkname">名称</label><input class="pd-input" id="mkname"></div>'),
          pdH('<button class="pd-btn" data-act="modal-close">取消</button><button class="pd-btn pd-btn-primary" data-act="fs-mkdir-ok">新建</button>'));
        break;
      case 'fs-mkdir-ok':
        fsOp('mkdir', '', document.getElementById('mkname').value.trim()).then(function () { closeModal(); fsLoad(); }).catch(function (er) { toast(er.message); });
        break;
      case 'fs-rename':
        modal(pdT('重命名'), pdH('<div class="pd-field"><label for="rnname">新名称</label><input class="pd-input" id="rnname" value="') + esc(t.dataset.name) + '"></div>',
          pdH('<button class="pd-btn" data-act="modal-close">取消</button><button class="pd-btn pd-btn-primary" data-act="fs-rename-ok" data-path="') + esc(t.dataset.path) + pdH('">确定</button>'));
        break;
      case 'fs-rename-ok':
        fsOp('rename', t.dataset.path, document.getElementById('rnname').value.trim()).then(function () { closeModal(); fsLoad(); }).catch(function (er) { toast(er.message); });
        break;
      case 'fs-delete':
        confirmBox(pdT('删除'), isWsSrc() ? pdT('确定删除「') + esc(t.dataset.name) + pdT('」？文件会移到电脑的回收站。') : pdT('确定从手机上删除「') + esc(t.dataset.name) + pdT('」？删除后无法恢复。'), pdT('删除'), function () {
          fsOp('delete', t.dataset.path).then(function () { toast(pdT('已删除')); fsLoad(); }).catch(function (er) { toast(er.message); });
        });
        break;
      case 'fs-save': fsSave(t.dataset.path, t.dataset.ws); break;
      case 'fs-root':
        if (isWsSrc()) { workspaceForm(wsById(ph.ws)); } else { phoneRootPicker(''); }
        break;
      case 'phone-browse': phoneRootPicker(t.dataset.path); break;
      case 'phone-setroot':
        phoneCall('setRoot', { path: t.dataset.path }).then(function () { closeModal(); toast(pdT('已更换手机工作空间')); ph.path = ''; fsLoad(); }).catch(function (er) { toast(er.message); });
        break;
      // 发送文件确认
      case 'send-files-ok':
        closeModal();
        toast(pdT('正在发送 ') + sendQueue.length + pdT(' 个文件…'));
        uploadForm(computerId ? P + '/api/assistant/upload' : '/admin/api/assistant/files', sendQueue).catch(function (e) { toast(e.message); });
        sendQueue = [];
        break;
      // 设置
      case 'theme': save('pd.theme', t.dataset.theme); applyTheme(); renderMain(); break;
      case 'pick-folder':
        api('POST', '/admin/api/pick-folder', { prompt: t.dataset.prompt }).then(function (r) {
          if (!r.path) { return; }
          var input = document.getElementById(t.dataset.target);
          if (input) { input.value = r.path; }
          var name = t.dataset.name && document.getElementById(t.dataset.name);
          if (name && !name.value.trim()) { name.value = r.name; }
        }).catch(function (er) { toast(er.message); });
        break;
      case 'open-inbox': api('POST', '/admin/api/open', { which: 'inbox' }).catch(function (er) { toast(er.message); }); break;
      case 'save-transfer':
        api('PATCH', '/admin/api/config', {
          inboxDir: document.getElementById('inbox').value.trim(),
          assistantReceive: document.getElementById('assistant-receive').checked,
          assistantAutoSmall: document.getElementById('assistant-small').checked,
          notify: { kind: document.getElementById('nkind').value, url: document.getElementById('nurl').value.trim(), topic: document.getElementById('ntopic').value.trim() }
        }).then(function () { toast(pdT('已保存')); loadHost(); }).catch(function (er) { toast(er.message); });
        break;
      case 'quit':
        confirmBox(pdT('退出服务'), pdT('退出后手机将无法连接这台电脑，直到服务再次启动。'), pdT('退出'), function () {
          api('POST', '/admin/api/quit').then(function () { app.innerHTML = pdH('<div class="pd-center"><div class="pd-muted">服务已退出，可以关闭此窗口</div></div>'); });
        });
        break;
      case 'ws-add': workspaceForm(); break;
      case 'ws-edit': workspaceForm(host.workspaces.filter(function (w) { return w.id === id; })[0]); break;
      case 'ws-save':
        api('POST', '/admin/api/workspaces', { id: id, name: document.getElementById('wname').value, rootPath: document.getElementById('wpath').value, readOnly: document.getElementById('wro').checked })
          .then(function () { closeModal(); toast(pdT('已保存')); loadHost().then(function () { renderMain(); if (route().page === 'phone') { fsLoad(); } }); }).catch(function (er) { toast(er.message); });
        break;
      case 'ws-del':
        confirmBox(pdT('删除工作区'), pdT('只移除这个工作区的配置，电脑上的文件不会被删除。'), pdT('删除'), function () {
          api('DELETE', '/admin/api/workspaces/' + encodeURIComponent(id)).then(function () { toast(pdT('已删除')); loadHost().then(renderMain); }).catch(function (er) { toast(er.message); });
        });
        break;
      case 'dev-revoke':
        confirmBox(pdT('吊销设备'), pdT('吊销后「') + esc(t.dataset.name) + pdT('」将立即断开，需要重新扫码配对。'), pdT('吊销'), function () {
          api('DELETE', '/admin/api/devices/' + encodeURIComponent(id)).then(function () { toast(pdT('已吊销')); return loadHost(); }).catch(function (er) { toast(er.message); });
        });
        break;
      case 'dev-remove':
        confirmBox(pdT('移除设备'), pdT('移除「') + esc(t.dataset.name) + pdT('」后，它需要重新扫码配对才能再连接。'), pdT('移除'), function () {
          api('POST', '/admin/api/devices/' + encodeURIComponent(id) + '/remove').then(function () { toast(pdT('已移除')); return loadHost(); }).catch(function (er) { toast(er.message); });
        });
        break;
      case 'dev-remove-offline':
        var off = host.devices.filter(function (d) { return d.platform !== 'computer' && d.platform !== 'windows' && d.platform !== 'darwin' && d.platform !== 'linux' && (!d.online || d.revoked); });
        confirmBox(pdT('移除全部不在线设备'), pdT('将移除 ') + off.length + pdT(' 台不在线的设备，它们需要重新扫码配对才能再连接。'), pdT('移除'), function () {
          Promise.all(off.map(function (d) { return api('POST', '/admin/api/devices/' + encodeURIComponent(d.id) + '/remove').catch(function () {}); }))
            .then(function () { toast(pdT('已移除')); return loadHost(); });
        });
        break;
      case 'ctl-revoke':
        api('POST', '/admin/api/control/revoke').then(function (st) {
          if (host) { host.control = st; }
          syncControlBanner();
          toast(pdT('已断开手机远程控制'));
        }).catch(function (er) { toast(er.message); });
        break;
      case 'ctl-perm':
        api('POST', '/admin/api/control/permissions', { kind: t.dataset.kind || '' }).then(function (st) {
          if (host) { host.control = st; }
          toast(pdT('请在系统弹窗里允许权限，授权后会自动刷新'));
          if (host && route().section === 'security') { refreshSettings('security'); }
          // 授权后系统需要一点时间生效，自动多查几次，不用手动来回点
          var tries = 0;
          (function poll() {
            setTimeout(function () {
              tries++;
              loadHost().then(function () {
                var caps = (host && host.control && host.control.capabilities) || {};
                if (caps.accessibilityGranted) {
                  if (route().section === 'security') { refreshSettings('security'); }
                  return;
                }
                if (tries < 12) { poll(); }
                else { toast(pdT('如果已经授权，点「重启电脑端服务」后再刷新')); }
              });
            }, 1500);
          })();
        }).catch(function (er) { toast(er.message); });
        break;
      case 'restart-service':
        confirmBox(pdT('重启电脑端服务'), pdT('手机连接会短暂断开，几秒后自动恢复；正在运行的任务会回到可继续状态。'), pdT('重启'), function () {
          api('POST', '/admin/api/restart').then(function () {
            toast(pdT('正在重启，请稍候…'));
          }).catch(function (er) { toast(er.message); });
        });
        break;
      case 'ctl-refresh':
        loadHost();
        break;
      default:
        PDX.act(act, t, e);
        break;
    }
  });

  /** kickPhone：移除一台手机——先断开并吊销，再从列表删除，需要重新扫码配对才能再连接 */
  function kickPhone(id, name) {
    confirmBox(pdT('移除手机'), pdT('移除「') + esc(name) + pdT('」后它会立即断开，需要重新扫码配对才能再连接。'), pdT('移除'), function () {
      api('DELETE', '/admin/api/devices/' + encodeURIComponent(id))
        .then(function () { return api('POST', '/admin/api/devices/' + encodeURIComponent(id) + '/remove'); })
        .then(function () { toast(pdT('已移除')); if (ph.dev === id) { ph.dev = ''; ph.kind = ''; } fsLoad(); loadHost(); })
        .catch(function (er) { toast(er.message); });
    });
  }

  /** deleteSession：删除聊天记录（电脑和手机都隐藏，电脑上的 Agent 会话记录保留） */
  function deleteSession(id) {
    var s = session(id);
    confirmBox(pdT('删除该聊天'), pdT('删除后会在电脑和手机上一起移除这条聊天记录。') + (s && s.kind === 'assistant' ? pdT('之后可在「+」里重新打开文件传输助手。') : ''), pdT('删除'), function () {
      api('POST', P + '/api/sessions/' + encodeURIComponent(id) + '/hide').then(function () {
        hideSession(id);
        if (route().sid === id) { location.hash = 'chat'; }
        renderList();
        renderRail();
        toast(pdT('已删除'));
      }).catch(function (er) { toast((er && er.message) || pdT('删除失败')); });
    });
  }

  /** openAssistant：打开文件传输助手；删除过的重新显示 */
  function openAssistant() {
    api('POST', P + '/api/sessions/assistant/unhide').then(function (sess) {
      unhideSession(sess.id || 'assistant');
      var i = -1;
      for (var k = 0; k < sessions.length; k++) { if (sessions[k].id === (sess.id || 'assistant')) { i = k; break; } }
      if (i >= 0) { sessions[i] = sess; } else { sessions.push(sess); }
      location.hash = 'chat/' + encodeURIComponent(sess.id || 'assistant');
      renderList();
      renderRail();
    }).catch(function () { toast(pdT('暂时无法打开，请稍后再试')); });
  }

  /** itemOf：会话里的一条消息 */
  function itemOf(sid, seq) {
    var lg = logs[sid];
    return lg && buildItems(lg.events).filter(function (x) { return x.seq === seq; })[0];
  }

  /** copyFileMsg：把记录里的图片或文件复制到系统剪贴板 */
  function copyFileMsg(seq) {
    api('POST', '/admin/api/assistant/copy', { seq: seq }).then(function () { toast(pdT('已复制')); }).catch(function (er) { toast(er.message); });
  }

  /** chatMenu：聊天窗口右上角菜单 */
  function chatMenu(k, sid) {
    var s = session(sid);
    if (k === 'copy-all') { copyText(chatText(sid)); }
    if (k === 'delete') { deleteSession(sid); }
    if (k === 'clear-assistant') {
      confirmBox(pdT('清空传输历史？'), pdT('这会清空所有设备上的传输聊天记录，已收发的文件会保留。'), pdT('清空'), function () {
        api('DELETE', P + '/api/assistant/events').then(function (event) {
          onEvent(event);
          toast(pdT('已清空传输历史'));
        }).catch(function (er) { toast(er.message); });
      });
    }
    if (k === 'mute' && s) { patchSession(s, { muted: !s.muted }, s.muted ? pdT('已打开提醒') : pdT('已关闭提醒')); }
    if (k === 'ai-assistant' && s) { PDX.aiAssistantDialog(s); }
    if (k === 'pin' && s) {
      api('PATCH', P + '/api/sessions/' + encodeURIComponent(sid), { pinned: !s.pinned }).then(function (s2) { s.pinned = s2.pinned; renderList(); }).catch(function (er) { toast(er.message); });
    }
  }

  // 选中文档问答中的文字后，整理知识库时只使用这段内容
  document.addEventListener('selectionchange', function () {
    if (!documentView) { return; }
    var selected = selectedDocChatText();
    if (selected) { documentView.knowledgeSelection = selected; }
  });

  function openDocContextMenu(view, x, y, targetText, isSel, ctxOverride) {
    if (!view || !targetText) { return; }
    var docMenuItems = [
      ['doc-explain-sel', pdT('AI 解读此段（AI 增强阅读）'), false, 'sparkles'],
      ['doc-quick-ask-sel', pdT('问 AI'), false, 'wand-sparkles'],
      ['doc-ask-sel', isSel ? pdT('问文档 AI（附前后3行上下文）') : pdT('用此处内容问文档 AI'), false, 'messages-square'],
      ['doc-copy-sel', isSel ? pdT('复制选中的文字') : pdT('复制此段'), false, 'copy']
    ];
    popMenu(x, y, docMenuItems).then(function (k) {
      if (!k || !documentView || documentView !== view) { return; }
      var qctx = ctxOverride || extractDocContext(view, targetText) || { selected: targetText, before: [], after: [] };
      if (k === 'doc-copy-sel') { copyText(targetText); }
      else if (k === 'doc-explain-sel' && window.PDDocAssist) {
        PDDocAssist.triggerContextExplain(view, qctx.selected || targetText, (qctx.before || []).join('\n'), (qctx.after || []).join('\n'));
      } else if (k === 'doc-quick-ask-sel' && window.PDDocAssist) {
        view.quote = qctx;
        PDDocAssist.openQuickAI(view);
      } else if (k === 'doc-ask-sel') {
        view.quote = qctx;
        saveDocScroll(view);
        location.hash = documentURL(view.ws, view.file) + '?ask';
      }
    });
  }

  window.addEventListener('message', function (e) {
    var d = e && e.data;
    if (!d || typeof d !== 'object' || !d.type || String(d.type).indexOf('pd-web-') !== 0) { return; }
    var view = documentView;
    var body = document.getElementById('doc-preview-body');
    var frame = document.getElementById('pd-browser-iframe');
    if (!view || !documentActive(view) || !body || !body.classList.contains('pd-doc-web-body') || !frame || e.source !== frame.contentWindow) { return; }
    if (d.type === 'pd-web-ready') {
      var list = Array.isArray(d.toc) ? d.toc : [];
      view.toc = list.map(function (h, i) {
        return { id: 'pd-web-h-' + i, webIndex: typeof h.index === 'number' ? h.index : i, level: parseInt(h.level, 10) || 1, text: String(h.text || '').trim() };
      }).filter(function (h) { return h.text; });
      syncDocOutlinePanel(view);
      if (window.PDDocAssist && PDDocAssist.onWebTocUpdated) { PDDocAssist.onWebTocUpdated(view); }
    } else if (d.type === 'pd-web-rects') {
      if (window.PDDocAssist && PDDocAssist.onWebRects) { PDDocAssist.onWebRects(view, d); }
    } else if (d.type === 'pd-web-contextmenu') {
      var fr = frame.getBoundingClientRect();
      var x = fr.left + (+d.clientX || 0);
      var y = fr.top + (+d.clientY || 0);
      var txt = String(d.targetText || d.selected || '').trim();
      var override = {
        selected: txt,
        displaySelected: txt,
        before: d.before ? String(d.before).split('\n').filter(Boolean) : [],
        after: d.after ? String(d.after).split('\n').filter(Boolean) : []
      };
      openDocContextMenu(view, x, y, txt, !!d.selected, override);
    } else if (d.type === 'pd-web-dblclick') {
      if (window.PDDocAssist && PDDocAssist.isDoubleTapEnabled && PDDocAssist.isDoubleTapEnabled() && d.anchor) {
        PDDocAssist.triggerContextExplain(view, d.anchor, d.before || '', d.after || '');
      }
    } else if (d.type === 'pd-web-outside-tap') {
      closeMenu();
      if (window.PDDocAssist && PDDocAssist.onOutsideTap) { PDDocAssist.onOutsideTap(); }
    }
  });

  document.addEventListener('pointerdown', function (e) {
    if (document.getElementById('menu') && (!e.target || !e.target.closest || !e.target.closest('#menu'))) {
      closeMenu();
    }
  }, true);

  // 右键：消息与文档问答可复制/粘贴部分文字、删除、复制全部；会话可置顶、标为已读或未读
  document.addEventListener('contextmenu', function (e) {
    var msg = e.target.closest('.pd-msg,.pd-sys');
    var row = e.target.closest('.pd-row[data-sid]');
    var phone = e.target.closest('.pd-row[data-phone]');
    var fsr = e.target.closest('.pd-fsrow');
    var pv = e.target.closest('.pd-viewer img[data-seq]');
    var input = e.target.closest('#input, #doc-input');
    if (input) {
      e.preventDefault();
      var selectedText = input.value.slice(input.selectionStart || 0, input.selectionEnd || 0);
      var hasInputSelection = (input.selectionEnd || 0) > (input.selectionStart || 0);
      var menuItems = [['edit-cut', pdT('剪切'), false, 'scissors'], ['edit-copy', pdT('复制'), false, 'copy']];
      menuItems.push(['edit-paste', pdT('粘贴'), false, 'clipboard-paste'], ['edit-select', pdT('全选'), false, 'list-checks']);
      if (input.id === 'input') {
        if (promptHistory.sid === route().sid) {
          menuItems.push('-', ['prompt-history-prev', pdT('上一条历史提示词'), false, 'chevron-up'],
            ['prompt-history-next', pdT('下一条历史提示词'), false, 'chevron-down'],
            ['prompt-history-exit', pdT('返回原草稿'), false, 'undo-2']);
        } else {
          menuItems.push('-', ['prompt-history-prev', pdT('复用上一条提示词'), false, 'history']);
        }
      }
      if (input.value) { menuItems.push('-', ['edit-clear', pdT('清空输入框'), false, 'eraser']); }
      popMenu(e.clientX, e.clientY, menuItems).then(function (action) {
        if (!action) { return; }
        if (action === 'edit-copy') { copyText(selectedText || input.value); }
        else if (action === 'edit-cut') {
          if (hasInputSelection) {
            copyText(selectedText);
            input.setRangeText('', input.selectionStart, input.selectionEnd, 'end');
            input.dispatchEvent(new Event('input', { bubbles: true }));
          }
        } else if (action === 'edit-paste') { pasteIntoInput(input); }
        else if (action === 'edit-select') { input.focus(); input.select(); }
        else if (action === 'edit-clear') { input.value = ''; input.dispatchEvent(new Event('input', { bubbles: true })); input.focus(); }
        else if (action === 'prompt-history-prev') { movePromptHistory(-1); input.focus(); }
        else if (action === 'prompt-history-next') {
          if (promptHistory.sid !== route().sid) { exitPromptHistory(false); }
          else { movePromptHistory(1); }
          input.focus();
        } else if (action === 'prompt-history-exit') { exitPromptHistory(true); input.focus(); }
      });
      return;
    }
    if (pv) {
      e.preventDefault();
      popMenu(e.clientX, e.clientY, [['copy-file', pdT('复制图片'), false, 'copy']]).then(function (k) { if (k) { copyFileMsg(+pv.dataset.seq); } });
      return;
    }
    if (fsr) {
      e.preventDefault();
      var fsItems = [];
      if (fsr.dataset.dir === '1' && isWsSrc()) {
        fsItems.push(['folder-agent-pick', pdT('用 Agent 提问此文件夹'), false, 'message-square-plus']);
      }
      if (computerId) { if (fsr.dataset.dir !== '1') { fsItems.push(['fs-download', pdT('下载'), false, 'download']); } }
      else if (isWsSrc()) { fsItems.push(['fs-reveal', pdT('在访达中显示'), false, 'folder-open']); }
      else if (fsr.dataset.dir !== '1') { fsItems.push(['phone-fetch', pdT('存到电脑'), false, 'download']); }
      if (filesRoute(route()) && canEditFs()) { fsItems.push(['fs-rename', pdT('重命名'), false, 'pencil'], ['fs-delete', pdT('删除'), true, 'trash']); }
      if (fsItems.length) {
        popMenu(e.clientX, e.clientY, fsItems).then(function (k) {
          if (!k) { return; }
          if (k === 'folder-agent-pick') {
            var rel = fsr.dataset.path || '.';
            var folderName = fsr.dataset.name || rel.split('/').pop() || pdT('文件夹');
            folderAgentPicker(rel, ph.ws, folderName);
            return;
          }
          var b = document.createElement('button');
          b.hidden = true; b.dataset.act = k; b.dataset.path = fsr.dataset.path; b.dataset.name = fsr.dataset.name;
          document.body.appendChild(b); b.click(); b.remove();
        });
      }
      return;
    }
    if (phone) {
      e.preventDefault();
      popMenu(e.clientX, e.clientY, [['kick', pdT('移除这台手机'), true, 'trash']]).then(function (k) { if (k === 'kick') { kickPhone(phone.dataset.phone, phone.dataset.name); } });
      return;
    }
    var docBody = e.target.closest && e.target.closest('#doc-preview-body');
    if (docBody && documentView && !isImage(documentView.file)) {
      var docSelObj = window.getSelection();
      var docSel = docSelObj && docSelObj.rangeCount && docBody.contains(docSelObj.anchorNode) ? String(docSelObj).trim() : '';
      var block = !docSel && e.target.closest('p,li,h1,h2,h3,h4,h5,h6,blockquote,tr,pre');
      var targetText = docSel || (block ? (block.innerText || block.textContent || '').trim() : '');
      if (targetText) {
        e.preventDefault();
        openDocContextMenu(documentView, e.clientX, e.clientY, targetText, !!docSel, null);
        return;
      }
    }
    var docMsgsEl = e.target.closest && e.target.closest('#doc-msgs');
    if (docMsgsEl && documentView) {
      var docChatSelObj = window.getSelection();
      var docChatSel = docChatSelObj && docChatSelObj.rangeCount && docMsgsEl.contains(docChatSelObj.anchorNode) ? String(docChatSelObj).trim() : '';
      var docBubble = e.target.closest('.pd-doc-question, .pd-doc-answer, .pd-doc-reasoning > div');
      var docBlock = docBubble || e.target.closest('p, li, h1, h2, h3, h4, h5, h6, blockquote, pre, tr');
      var blockText = docBlock ? (docBlock.innerText || docBlock.textContent || '').trim() : '';
      var docTurns = (documentView.chat && documentView.chat.turns) ? documentView.chat.turns : [];
      var docChatItems = [];
      if (docChatSel) {
        docChatItems.push(
          ['doc-chat-copy-sel', pdT('复制选中的文字'), false, 'copy'],
          ['doc-chat-paste-sel', pdT('粘贴选中文字到输入框'), false, 'clipboard-paste']
        );
      }
      if (blockText) {
        docChatItems.push(
          ['doc-chat-copy-block', docChatSel ? pdT('复制整段内容') : pdT('复制'), false, 'copy'],
          ['doc-chat-paste-block', pdT('填入输入框'), false, 'corner-up-left'],
          ['doc-chat-fav', pdT('收藏'), false, 'star']
        );
      }
      if (docTurns.length) {
        if (docChatItems.length) { docChatItems.push('-'); }
        docChatItems.push(['doc-chat-copy-all', pdT('复制全部问答'), false, 'copy']);
      }
      if (docChatItems.length) {
        e.preventDefault();
        popMenu(e.clientX, e.clientY, docChatItems).then(function (k) {
          if (!k) { return; }
          if (k === 'doc-chat-copy-sel') { copyText(docChatSel); }
          else if (k === 'doc-chat-paste-sel') { insertTextIntoInput(document.getElementById('doc-input'), docChatSel); }
          else if (k === 'doc-chat-copy-block') { copyText(blockText); }
          else if (k === 'doc-chat-paste-block') { insertTextIntoInput(document.getElementById('doc-input'), blockText); }
          else if (k === 'doc-chat-fav') { PDX.favoriteText(docChatSel || blockText, documentName(documentView.file)); }
          else if (k === 'doc-chat-copy-all') {
            var allTxt = docTurns.map(function (t) {
              return pdT('问：') + (t.question || '') + '\n\n' + pdT('答：') + (t.answer || '');
            }).join('\n\n---\n\n');
            copyText(allTxt);
          }
        });
        return;
      }
    }
    // 输入框保留系统菜单（粘贴等），其他地方不显示网页引擎自带的「返回、重新载入」
    if (!msg && !row) {
      if (!e.target.closest('input,textarea,[contenteditable]')) { e.preventDefault(); }
      return;
    }
    e.preventDefault();
    if (msg) {
      var sid = route().sid, seq = +msg.dataset.seq;
      var sel = String(window.getSelection() || '');
      var items = [];
      if (sel) { items.push(['copy-sel', pdT('复制选中的文字'), false, 'copy']); }
      var mi0 = itemOf(sid, seq);
      var isFile = !!mi0 && mi0.t === 'file';
      items.push(isFile ? ['copy-file', isImage(mi0.name) ? pdT('复制图片') : pdT('复制文件'), false, 'copy'] : ['copy', pdT('复制'), false, 'copy']);
      if (mi0 && mi0.t === 'user' && !mi0.phone && session(sid) && (session(sid).kind === 'ai' || isAgent(session(sid)))) {
        items.push(['reuse-prompt', pdT('复用这条提示词'), false, 'corner-up-left']);
      }
      if (!isFile) { items.push(['fav', pdT('收藏'), false, 'star']); }
      items.push(['copy-all', pdT('复制全部对话'), false, 'copy'], '-', ['delete', pdT('删除'), true, 'trash']);
      popMenu(e.clientX, e.clientY, items).then(function (k) {
        if (k === 'copy-sel') { copyText(sel); }
        if (k === 'copy-file') { copyFileMsg(seq); }
        if (k === 'copy') { copyText(itemText(sid, seq)); }
        if (k === 'reuse-prompt' && mi0) {
          var input = document.getElementById('input');
          if (input) {
            promptHistory = { sid: '', items: [], index: 0, draft: '' };
            input.value = mi0.text || '';
            saveDraft(sid, input.value);
            syncSend();
            autoGrow(input);
            renderCmds();
            renderPromptHistory();
            input.focus();
            input.setSelectionRange(input.value.length, input.value.length);
          }
        }
        if (k === 'fav') { PDX.favoriteText(itemText(sid, seq), session(sid) ? title(session(sid)) : ''); }
        if (k === 'copy-all') { copyText(chatText(sid)); }
        if (k === 'delete') {
          confirmBox(pdT('删除消息？'), pdT('只删除本机上的消息。'), pdT('删除'), function () {
            (hidden[sid] = hidden[sid] || []).push(seq);
            save('pd.hidden', hidden);
            renderMsgs(false);
          });
        }
      });
      return;
    }
    var s = session(row.dataset.sid);
    popMenu(e.clientX, e.clientY, [['pin', s.pinned ? pdT('取消置顶') : pdT('置顶'), false, 'pin'], [unread[s.id] ? 'read' : 'unread', unread[s.id] ? pdT('标为已读') : pdT('标为未读'), false, 'message-circle'], '-', ['multi', pdT('批量清理'), false, 'list-checks'], ['delete', pdT('删除'), true, 'trash']]).then(function (k) {
      if (k === 'multi') { selMode = true; selected = {}; selected[s.id] = true; renderList(); }
      if (k === 'delete') { deleteSession(s.id); }
      if (k === 'pin') { chatMenu('pin', s.id); }
      if (k === 'read') { setUnread(s.id, 0); renderList(); renderRail(); }
      if (k === 'unread') { setUnread(s.id, 1); renderList(); renderRail(); }
    });
  });

  var composing = false, composeEnd = 0;
  document.addEventListener('compositionstart', function () { composing = true; });
  document.addEventListener('compositionend', function () { composing = false; composeEnd = Date.now(); });
  document.addEventListener('keydown', function (e) {
    if ((e.ctrlKey || e.metaKey) && !e.altKey) {
      if (e.key === '=' || e.key === '+' || e.code === 'NumpadAdd') {
        e.preventDefault(); applyFontScale(fontScale + 5); toast(pdT('字号') + '：' + fontScale + '%'); return;
      }
      if (e.key === '-' || e.key === '_' || e.code === 'NumpadSubtract') {
        e.preventDefault(); applyFontScale(fontScale - 5); toast(pdT('字号') + '：' + fontScale + '%'); return;
      }
      if (e.key === '0' || e.code === 'Numpad0') {
        e.preventDefault(); applyFontScale(100); toast(pdT('字号') + '：100%'); return;
      }
    }
    var dialog = modalRoot.querySelector('[role="dialog"]');
    if (e.key === 'Tab' && dialog) {
      var focusable = Array.from(dialog.querySelectorAll('button, input, textarea, select, a[href], [tabindex]')).filter(function (el) {
        return !el.disabled && el.tabIndex >= 0 && el.getClientRects().length > 0;
      });
      var boundary = e.shiftKey ? focusable[0] : focusable[focusable.length - 1];
      if (boundary && (!dialog.contains(document.activeElement) || document.activeElement === boundary)) {
        e.preventDefault();
        (e.shiftKey ? focusable[focusable.length - 1] : focusable[0]).focus();
      }
      return;
    }
    var ime = e.isComposing || e.keyCode === 229 || composing || Date.now() - composeEnd < 100;
    if (documentView && e.target.id === 'doc-input' && e.key === 'Enter') {
      if (e.ctrlKey || e.metaKey) {
        e.preventDefault();
        insertTextIntoInput(e.target, '\n');
        return;
      }
      if (!e.shiftKey && !e.altKey && !ime) {
        e.preventDefault();
        sendDocumentQuestion(documentView);
        return;
      }
    }
    if (e.key === 'Escape') {
      var hadModalOrMenu = !!modalRoot.innerHTML || !!menuRoot.innerHTML;
      closeMenu();
      if (modalRoot.innerHTML) { if (pairInfo && route().page !== 'pair') { closePair(); } else { closeModal(); } }
      else if (!hadModalOrMenu && docFullscreen) { toggleDocFullscreen(false); }
    }
    var cmds = document.getElementById('cmds');
    if (e.target.id === 'input' && cmds && !cmds.hidden && !ime) {
      var n = cmds.children.length;
      if (e.key === 'ArrowDown' || e.key === 'ArrowUp') { e.preventDefault(); cmdIndex = (cmdIndex + (e.key === 'ArrowDown' ? 1 : n - 1)) % n; renderCmds(); return; }
      if ((e.key === 'Enter' && !e.shiftKey) || e.key === 'Tab') { e.preventDefault(); pickCmd(cmds.children[cmdIndex].dataset.cmd); return; }
      if (e.key === 'Escape') { cmds.hidden = true; return; }
    }
    if (e.target.id === 'input' && !ime && !e.ctrlKey && !e.metaKey && !e.altKey && (e.key === 'ArrowUp' || e.key === 'ArrowDown')) {
      var input = e.target;
      var startLine = input.value.lastIndexOf('\n', Math.max(0, input.selectionStart - 1)) < 0;
      var endLine = input.value.indexOf('\n', input.selectionEnd) < 0;
      var canHistory = e.key === 'ArrowUp' ? startLine : endLine;
      if ((canHistory || promptHistory.sid === route().sid) && movePromptHistory(e.key === 'ArrowUp' ? -1 : 1)) { e.preventDefault(); return; }
    }
    if ((e.target.id === 'pd-browser-url' || e.target.id === 'pd-browser-search') && e.key === 'Enter' && !ime) {
      e.preventDefault();
      if (e.target.value.trim()) { browserOpenUrl(e.target.value, '', true); }
      return;
    }
    if (e.target.id === 'input' && e.key === 'Enter' && !e.shiftKey && !ime) {
      e.preventDefault();
      send();
    }
  });
  document.addEventListener('click', function (e) {
    var histDot = e.target.closest && e.target.closest('[data-hist-seq]');
    if (histDot) {
      var hSeq = +histDot.dataset.histSeq;
      var msgsEl = document.getElementById('msgs');
      if (msgsEl) {
        var target = msgsEl.querySelector('.pd-msg[data-seq="' + hSeq + '"]');
        if (target) {
          var mr = msgsEl.getBoundingClientRect(), tr = target.getBoundingClientRect();
          msgsEl.scrollTo({ top: msgsEl.scrollTop + (tr.top - mr.top) - 16, behavior: 'smooth' });
          target.classList.add('pd-hist-flash');
          setTimeout(function () { target.classList.remove('pd-hist-flash'); }, 1200);
        }
        Array.prototype.forEach.call(msgsEl.parentElement.querySelectorAll('.pd-hist-dot'), function (x) { x.classList.remove('active'); });
        histDot.classList.add('active');
      }
    }
  });

  document.addEventListener('pointerdown', function (e) {
    var h = e.target.closest && e.target.closest('.pd-md-img-handle');
    if (!h) { return; }
    var wrap = h.closest('.pd-md-img'), box = wrap && wrap.querySelector('.pd-md-img-box');
    if (!wrap || !box) { return; }
    e.preventDefault();
    var startX = e.clientX, startW = box.clientWidth, maxW = Math.max(1, wrap.clientWidth);
    var lastPct = Math.max(20, Math.min(100, Math.round((startW / maxW) * 100)));
    function onMove(ev) {
      var nextPx = Math.max(maxW * 0.2, Math.min(maxW, startW + (ev.clientX - startX)));
      lastPct = Math.max(20, Math.min(100, Math.round((nextPx / maxW) * 100)));
      box.style.width = lastPct + '%';
      var resetBtn = wrap.querySelector('[data-act="md-img-reset"]');
      if (resetBtn) { resetBtn.textContent = lastPct + '%'; }
    }
    function onUp() {
      document.removeEventListener('pointermove', onMove);
      document.removeEventListener('pointerup', onUp);
      document.removeEventListener('pointercancel', onUp);
      saveMdImgPref(wrap.dataset.imgKey, { w: lastPct });
    }
    document.addEventListener('pointermove', onMove);
    document.addEventListener('pointerup', onUp);
    document.addEventListener('pointercancel', onUp);
  });

  document.addEventListener('wheel', function (e) {
    var box = e.target.closest && e.target.closest('.pd-mermaid-box');
    if (!box || !(e.ctrlKey || e.metaKey) || !box.querySelector('.pd-mermaid[data-code]:not(.pd-mermaid-todo)')) { return; }
    e.preventDefault();
    mermaidStep(box, e.deltaY < 0 ? 'in' : 'out');
  }, { passive: false });
  document.addEventListener('input', function (e) {
    if (e.target && e.target.id === 'anno-mode-prompt' && annoDraft) {
      var curM = annoDraft.activeModeId;
      annoDraft.modes = annoDraft.modes.map(function (m) { return m.id === curM ? { id: m.id, name: m.name, prompt: e.target.value, builtIn: !!m.builtIn } : m; });
      return;
    }
    if (e.target.id === 'doc-ai-endpoint') { checkDocumentProviderDraft(); }
    if (documentView && e.target.id === 'doc-input') { documentView.draft = e.target.value; autoGrow(e.target); }
    if (PDX.onInput(e.target)) { return; }
    if (e.target.id === 'input') {
      if (promptHistory.sid === route().sid) { promptHistory = { sid: '', items: [], index: 0, draft: '' }; }
      syncSend(); autoGrow(e.target); saveDraft(route().sid, e.target.value); cmdIndex = 0; renderCmds(); renderPromptHistory();
    }
    if (e.target.id === 'search') { query = e.target.value; renderList(); }
    if (e.target.id === 'ws-search') { wsQuery = e.target.value; renderList(); }
    if (e.target.id === 'settings-search') { settingsQuery = e.target.value; renderList(); }
    if (e.target.id === 'review-search') {
      reviewState.search = e.target.value;
      var pos = e.target.selectionStart || 0;
      renderReviewPane();
      var rs = document.getElementById('review-search');
      if (rs) { rs.focus(); try { rs.setSelectionRange(pos, pos); } catch (er) { /* 忽略 */ } }
    }
    if (e.target.id === 'win-opacity') { applyWinOpacity(e.target.value); }
    if (e.target.id === 'app-font-scale') { applyFontScale(e.target.value); }
  });

  document.addEventListener('change', function (e) {
    var t = e.target;
    if (t.id === 'anno-mode') {
      if (!annoDraft) { annoDraft = annotationFromHost(); }
      var taMode = document.getElementById('anno-mode-prompt');
      var oldModeId = annoDraft.activeModeId;
      if (taMode && oldModeId) {
        annoDraft.modes = annoDraft.modes.map(function (m) { return m.id === oldModeId ? { id: m.id, name: m.name, prompt: taMode.value.trim(), builtIn: !!m.builtIn } : m; });
      }
      annoDraft.activeModeId = t.value;
      refreshAnnoSettings();
      return;
    }
    if (t.id === 'doc-ai-format') { checkDocumentProviderDraft(); return; }
    if (t.id === 'review-scope') {
      var val = t.value;
      if (val === 'all') {
        reviewState.mode = 'all';
        reviewState.activeRef = '';
      } else if (val.indexOf('round:') === 0) {
        reviewState.mode = 'round';
        reviewState.roundSeq = parseInt(val.slice(6), 10) || 0;
      }
      var filesNow = currentReviewFiles();
      if (filesNow.length) {
        var found = filesNow.filter(function (f) { return f.path === reviewState.activePath; })[0] || filesNow[0];
        reviewState.activePath = found.path;
        reviewState.activeRef = reviewState.mode === 'round' ? (found.ref || '') : '';
        loadReviewDetail(reviewState.sid, reviewState.activePath, reviewState.activeRef);
      } else {
        reviewState.detail = null;
        renderReviewPane();
      }
      return;
    }
    if (t.id === 'app-language') { PdI18n.choose(t.value); return; }
    if (t.id === 'markdown-font') { save('pd.markdownFont', t.value); applyMarkdownFont(); return; }
    if (t.id === 'doc-settings-preset') {
      var chosenP = docPromptPresets().filter(function (p) { return p.id === t.value; })[0];
      var pBox = document.getElementById('doc-settings-prompt');
      if (chosenP && pBox) { pBox.value = chosenP.prompt; }
      return;
    }
    if (t.id === 'doc-history' && t.value && documentView) {
      var view = documentView, selectedChat = t.value;
      view.queued = [];
      view.autoFollow = true;
      runDocument(view, function () {
        return documentRequest(view, 'POST', selectedChat, '/open').then(function (chat) { view.chat = chat; });
      });
      return;
    }
    if (PDX.onChange(t)) { return; }
    if (t.id === 'file-any' || t.id === 'file-img' || t.id === 'fs-file') {
      var files = Array.prototype.slice.call(t.files || []);
      t.value = '';
      if (t.id === 'fs-file') { fsUpload(files); } else { sendFiles(files); }
      return;
    }
    if (t.classList.contains('pd-skill-pick')) {
      var ss = session(route().sid), k = skillList.filter(function (x) { return x.path === t.dataset.path; })[0];
      if (!ss || !k) { return; }
      var cur = (chosenSkills[ss.id] || []).filter(function (x) { return x.path !== k.path; });
      if (t.checked) {
        if (cur.length >= 8) { t.checked = false; toast(pdT('一次最多选 8 个')); return; }
        cur.push({ name: k.name, path: k.path });
      }
      chosenSkills[ss.id] = cur;
      renderChosen();
      return;
    }
    if (t.classList.contains('pd-skill-toggle')) {
      var s3 = session(route().sid), k3 = skillList.filter(function (x) { return x.path === t.dataset.path; })[0];
      if (!s3 || !k3) { return; }
      t.disabled = true;
      api('PUT', P + '/api/agents/' + s3.kind + '/skills?session=' + encodeURIComponent(s3.id), { path: k3.path, enabled: t.checked }).then(function () {
        k3.enabled = t.checked;
        if (!k3.enabled) { chosenSkills[s3.id] = (chosenSkills[s3.id] || []).filter(function (x) { return x.path !== k3.path; }); renderChosen(); }
        renderSkills(s3);
        toast(k3.enabled ? pdT('已启用，新开始的一轮生效') : pdT('已停用'));
      }).catch(function (er) { t.checked = !t.checked; t.disabled = false; toast(er.message); });
      return;
    }
    if (t.id === 'pause-all') { api('POST', '/admin/api/transfers/pause', { paused: t.checked }).then(loadHost).catch(function (er) { t.checked = !t.checked; toast(er.message); }); }
    else if (t.id === 'assistant-receive' || t.id === 'assistant-small') {
      var recvEl = document.getElementById('assistant-receive');
      var smallEl = document.getElementById('assistant-small');
      var recv = recvEl ? recvEl.checked : true;
      var autoSmall = smallEl ? smallEl.checked : false;
      if (smallEl) { smallEl.disabled = !recv; }
      t.disabled = true;
      api('PATCH', '/admin/api/config', { assistantReceive: recv, assistantAutoSmall: autoSmall }).then(function () {
        if (host && host.config) { host.config.assistantSync = { receive: recv, autoSmall: autoSmall }; }
        toast(pdT('已更新'));
      }).catch(function (er) {
        t.checked = !t.checked;
        if (smallEl && recvEl) { smallEl.disabled = !recvEl.checked; }
        toast(er.message);
      }).finally(function () {
        if (t.id === 'assistant-receive') { t.disabled = false; }
        else if (smallEl && recvEl) { smallEl.disabled = !recvEl.checked; }
      });
    }
    else if (/^f-/.test(t.id)) {
      var f = Object.assign({}, host.config.features);
      f[t.id.slice(2)] = t.checked;
      api('PATCH', '/admin/api/config', { features: f }).then(function () { toast(pdT('已更新')); loadHost(); }).catch(function (er) { toast(er.message); });
    } else if (t.id === 'idle') {
      var v = parseInt(t.value, 10);
      if (v > 0) { api('PATCH', '/admin/api/config', { terminalIdleHours: v }).then(function () { toast(pdT('已更新')); }).catch(function (er) { toast(er.message); }); }
    }
  });

  // 粘贴与拖入：聊天中发送（Agent 会话作为附件），手机文件中上传到当前目录
  function dropTarget() {
    var r = route();
    if (modalRoot.innerHTML) { return ''; }
    if (r.page === 'chat' && session(r.sid) && session(r.sid).kind !== 'terminal') { return 'chat'; }
    if ((r.page === 'phone' || r.page === 'discover') && fsReady() && !ph.readOnly) { return 'files'; }
    if (PDX.dropTarget(r)) { return 'clip'; }
    return '';
  }
  document.addEventListener('paste', function (e) {
    var tgt = dropTarget();
    if (!tgt) { return; }
    var files = pastedFiles(e);
    if (!files.length) { return; }
    e.preventDefault();
    if (tgt === 'chat') { sendFiles(files); } else if (tgt === 'clip') { PDX.addFiles(files); } else { fsUpload(files); }
  });
  document.addEventListener('dragover', function (e) {
    if (!dropTarget()) { return; }
    e.preventDefault();
    app.classList.add('pd-dragging');
  });
  document.addEventListener('dragleave', function (e) { if (!e.relatedTarget) { app.classList.remove('pd-dragging'); } });
  document.addEventListener('drop', function (e) {
    app.classList.remove('pd-dragging');
    var tgt = dropTarget();
    if (!tgt) { return; }
    e.preventDefault();
    var files = Array.prototype.slice.call((e.dataTransfer && e.dataTransfer.files) || []);
    if (tgt === 'chat') { sendFiles(files); } else if (tgt === 'clip') { PDX.addFiles(files); } else { fsUpload(files); }
  });
  document.addEventListener('visibilitychange', function () {
    if (document.visibilityState !== 'visible' || route().page !== 'chat') { return; }
    var sid = route().sid;
    if (sid) { loadLog(sid).then(function () { renderMsgs(false); }).catch(function () {}); }
  });
  window.addEventListener('focus', function () {
    if (route().page !== 'chat' || !route().sid) { return; }
    loadLog(route().sid).then(function () { renderMsgs(false); }).catch(function () {});
  });

  var lastPage = '';
  var phoneRefreshTimer = 0;
  var phoneRefreshBusy = false;
  var phoneRefreshHandler = function () {
    if (document.visibilityState !== 'visible' || phoneRefreshBusy) { return; }
    phoneRefreshBusy = true;
    var endpoint = computerId
      ? refreshPeerPhones()
      : api('GET', '/admin/api/state').then(function (state) {
        localHost = state;
        renderDeviceTrigger();
        updateFilePhones(state.devices);
        return refreshPeerPhones();
      });
    endpoint.catch(function () {}).finally(function () { phoneRefreshBusy = false; });
  };
  document.addEventListener('visibilitychange', phoneRefreshHandler);
  window.addEventListener('focus', phoneRefreshHandler);
  phoneRefreshTimer = setInterval(phoneRefreshHandler, 5000);
  window.addEventListener('hashchange', function () {
    var nextHash = location.hash || '#chat';
    if (navSkippingPush) {
      navSkippingPush = false;
    } else if (nextHash !== navLastHash) {
      navStack.push(navLastHash);
      if (navStack.length > 60) { navStack.shift(); }
    }
    navLastHash = nextHash;
    saveDocScroll(documentView);
    var r = route();
    closeMenu();
    if (modalRoot.innerHTML && !modalRoot.querySelector('[data-act="req"]') && !pairInfo) { closeModal(); }
    if (r.page === 'pair') { startPair(); return; }
    applyFileRoute(r);
    pending = [];
    // 同一页面内切换会话只刷新列表与聊天，保留图标栏
    if (lastPage === r.page && document.getElementById('rail')) {
      renderRail();
      renderList();
      renderMain();
    } else {
      render();
    }
    lastPage = r.page;
    renderDeviceTrigger();
    if (r.page === 'phone' || r.page === 'discover') {
      if (computerId) { save('pd.fileComputer', computerId); }
      applyFileRoute(r);
      renderDeviceTrigger();
      fsLoad();
    }
  });

  var resizeTimer = 0;
  window.addEventListener('resize', function () {
    if (winMode === 'phone' || Date.now() < winTransitionUntil) { return; }
    clearTimeout(resizeTimer);
    resizeTimer = setTimeout(function () {
      syncShellClass();
      renderWindowTools();
      renderRail();
      renderList();
      renderMain();
    }, 80);
  });

  /* ---------- 启动 ---------- */
  applyWinOpacity(winOpacity, true);
  applyFontScale(fontScale, true);
  if (!location.hash) { history.replaceState(null, '', '#chat'); }
  var r0 = route();
  applyFileRoute(r0);
  if (r0.page === 'phone' || r0.page === 'discover') { ph.phoneOwner = computerId; }
  if (computerId && (r0.page === 'phone' || r0.page === 'discover')) { save('pd.fileComputer', computerId); }
  lastPage = r0.page;
  render();
  if (r0.page === 'pair') { startPair(); }
  // 供应商名称用于标题栏显示
  Object.keys(AGENT).forEach(function (k) {
    api('GET', P + '/api/agents/' + k + '/providers').then(function (r) {
      (r.list || []).forEach(function (p) { providerNames[p.id] = p.name; });
      if (route().page === 'chat') { renderHead(); }
    }).catch(function () {});
  });
  loadHost().then(function () {
    if (computerId) { return; }
    refreshPins();
    loadSessions().then(function () {
      if (!isPhoneLayout() && route().page === 'chat' && !route().sid && !route().file) {
        var first = sessions.filter(function (s) { return s.kind === 'assistant' && !hiddenSess[s.id]; })[0];
        if (first) { location.hash = 'chat/' + encodeURIComponent(first.id); }
      } else if (route().page === 'chat') { renderMain(); }
    });
  });
  if (computerId) { loadRemoteHost(); }
  else {
    if (r0.page === 'phone' || r0.page === 'discover') { fsLoad(); }
    connect();
  }
  setUnread('', 0);
  // 电脑端状态（在线手机、配对请求）每 3 秒刷新
  setInterval(loadHost, 3000);
  if (computerId) { setInterval(loadRemoteHost, 8000); }
})();
