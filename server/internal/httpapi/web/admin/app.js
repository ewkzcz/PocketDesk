/**
 * 桌面端：布局对齐微信桌面版——左侧图标栏、中间列表、右侧内容。
 * 会话、聊天、审批、文件传输助手与手机端共用同一组接口（以「电脑」身份），两端记录与状态保持一致；
 * 桌面端特有：生成配对二维码、管理手机工作空间、电脑端设置。
 */
(function () {
  'use strict';

  var pdT = PdI18n.text, pdH = PdI18n.html;

  var P = '/admin/p';
  var app = document.getElementById('app');
  var modalRoot = document.getElementById('modal-root');
  var AGENT = { claude: 'Claude Code', codex: 'Codex', pi: 'Pi', dsh: 'DSH' };
  var SETTINGS = [
    ['overview', pdT('概览'), 'layout-grid'],
    ['workspaces', pdT('权限'), 'key-round'],
    ['devices', pdT('配对'), 'smartphone'],
    ['transfer', pdT('传输'), 'arrow-up-down'],
    ['security', pdT('安全'), 'shield'],
    ['appearance', pdT('外观'), 'palette'],
    ['documentAI', pdT('文档 AI'), 'messages-square'],
    ['about', pdT('关于'), 'info']
  ];

  /* ---------- 基础工具 ---------- */

  /** esc：转义 HTML */
  function esc(s) {
    return String(s == null ? '' : s).replace(/[&<>"']/g, function (c) {
      return { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c];
    });
  }

  /** api：调用接口，失败时抛出带提示文字的错误 */
  function api(method, path, body) {
    return fetch(path, {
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
    });
  }

  /** uploadForm：以表单上传文件 */
  function uploadForm(url, files) {
    var fd = new FormData();
    files.forEach(function (f) { fd.append('file', f, f.name); });
    return fetch(url, { method: 'POST', body: fd, credentials: 'same-origin' }).then(function (res) {
      return res.json().catch(function () { return null; }).then(function (data) {
        if (!res.ok) { throw new Error(PdI18n.error(data && data.message) || pdT('上传失败')); }
        return data;
      });
    });
  }

  var toastTimer = null;
  function toast(msg) {
    var el = document.getElementById('toast');
    el.textContent = msg;
    el.classList.add('show');
    clearTimeout(toastTimer);
    toastTimer = setTimeout(function () { el.classList.remove('show'); }, 1800);
  }

  /** store：本机偏好（未读数、已删除的消息、外观），读写失败时忽略 */
  function load(key, def) {
    try { var v = localStorage.getItem(key); return v ? JSON.parse(v) : def; } catch (e) { return def; }
  }
  function save(key, v) {
    try { localStorage.setItem(key, JSON.stringify(v)); } catch (e) { /* 无痕模式等情况不保存 */ }
  }

  /** copyText：复制到剪贴板 */
  function copyText(text) {
    var done = function () { toast(pdT('已复制')); };
    if (navigator.clipboard && navigator.clipboard.writeText) {
      navigator.clipboard.writeText(text).then(done, function () { copyFallback(text); done(); });
    } else {
      copyFallback(text);
      done();
    }
  }
  function copyFallback(text) {
    var ta = document.createElement('textarea');
    ta.value = text;
    ta.style.position = 'fixed';
    ta.style.opacity = '0';
    document.body.appendChild(ta);
    ta.select();
    try { document.execCommand('copy'); } catch (e) { /* 忽略 */ }
    ta.remove();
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

  /* ---------- Markdown ---------- */

  /** inline：行内格式（先转义再替换） */
  function inline(s) {
    var codes = [];
    s = esc(s).replace(/`([^`]+)`/g, function (_, c) { codes.push(c); return '\u0000' + (codes.length - 1) + '\u0000'; });
    s = s.replace(/\*\*\*(.+?)\*\*\*/g, '<strong><em>$1</em></strong>')
      .replace(/\*\*(.+?)\*\*/g, '<strong>$1</strong>')
      .replace(/(^|[^\w])__([^_\n]+?)__(?=[^\w]|$)/g, '$1<strong>$2</strong>')
      .replace(/(^|[^*])\*([^*\s][^*]*)\*/g, '$1<em>$2</em>')
      .replace(/~~([^~]+)~~/g, '<del>$1</del>')
      .replace(/\[([^\]]+)\]\((https?:\/\/[^)\s]+)\)/g, '<a href="$2" target="_blank" rel="noreferrer">$1</a>');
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
      return fetch('/admin/api/save-image?name=' + encodeURIComponent(name), { method: 'POST', body: blob, credentials: 'same-origin' }).then(function (res) {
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
              el.classList.remove('pd-mermaid-todo');
              el.innerHTML = r.svg;
              var st = mermaidStyle(code, r.svg), zw = /--w:([^;]+);--z:([^"]+)"/.exec(st);
              if (zw) { el.dataset.z = '1'; el.style.setProperty('--w', zw[1]); el.style.setProperty('--z', zw[2]); }
            }
          }, function () {
            document.querySelectorAll('[id^="dmm"]').forEach(function (x) { x.remove(); });
            el.classList.remove('pd-mermaid-todo');
          });
        });
      }, Promise.resolve());
    }).catch(function () {});
  }

  /** md：把 Agent 回复的 Markdown 转为 HTML（标题、列表、引用、表格、代码块） */
  function md(src) {
    var lines = String(src || '').replace(/\r\n?/g, '\n').split('\n');
    var out = [], i = 0, para = [];
    function flush() { if (para.length) { out.push('<p>' + para.map(inline).join('<br>') + '</p>'); para = []; } }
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
        out.push('<div class="pd-code"><div class="pd-code-bar"><span>' + esc(fence[1] || pdT('代码')) + pdH('</span><span><button class="pd-icon-btn" data-act="save-img" data-kind="code" title="保存为图片" aria-label="保存为图片">') + icon('image', 14) + pdH('</button><button class="pd-icon-btn" data-act="copy-code" title="复制代码" aria-label="复制代码">') + icon('copy', 14) + '</button></span></div><pre><code>' + esc(code.join('\n')) + '</code></pre></div>');
        continue;
      }
      var h = /^(#{1,6})\s+(.*)$/.exec(l);
      if (h) { flush(); var lv = Math.min(h[1].length, 4); out.push('<h' + lv + '>' + inline(h[2]) + '</h' + lv + '>'); i++; continue; }
      if (/^\s*(---|\*\*\*|___)\s*$/.test(l)) { flush(); out.push('<hr>'); i++; continue; }
      if (/^\s*>/.test(l)) {
        flush();
        var q = [];
        while (i < lines.length && /^\s*>/.test(lines[i])) { q.push(lines[i].replace(/^\s*>\s?/, '')); i++; }
        out.push('<blockquote>' + md(q.join('\n')) + '</blockquote>');
        continue;
      }
      if (/^\s*\|.*\|\s*$/.test(l) && i + 1 < lines.length && /^\s*\|?\s*:?-{2,}/.test(lines[i + 1])) {
        flush();
        var cells = function (row) { return row.trim().replace(/^\||\|$/g, '').split('|').map(function (c) { return c.trim(); }); };
        var head = cells(l);
        i += 2;
        var rows = [];
        while (i < lines.length && /^\s*\|.*\|\s*$/.test(lines[i])) { rows.push(cells(lines[i])); i++; }
        out.push('<table><tr>' + head.map(function (c) { return '<th>' + inline(c) + '</th>'; }).join('') + '</tr>' +
          rows.map(function (r) { return '<tr>' + r.map(function (c) { return '<td>' + inline(c) + '</td>'; }).join('') + '</tr>'; }).join('') + '</table>');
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
          return '<li>' + (task ? (task[1] === ' ' ? '☐ ' : '☑ ') + inline(task[2]) : inline(t).replace(/\n/g, '<br>')) + '</li>';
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
  function avatarHtml(kind, small) {
    var cls = 'pd-avatar' + (small ? ' pd-avatar-s' : '');
    // 头像设置（含「我」）优先；没有时再画默认图标
    var custom = (AGENT[kind] || kind === 'host') ? PDX.avatarHtml(kind, small) : '';
    if (custom) { return custom; }
    if (AGENT[kind]) { return '<div class="' + cls + '"><img alt="" src="/admin/avatars/' + kind + '.svg"></div>'; }
    var sz = small ? 15 : 17;
    if (kind === 'folder') { return '<div class="' + cls + ' pd-av-tile pd-av-folder">' + icon('folder', sz) + '</div>'; }
    if (kind === 'document') { return '<div class="' + cls + ' pd-av-tile pd-av-doc">' + icon('file-text', sz) + '</div>'; }
    if (kind === 'assistant') { return '<div class="' + cls + ' pd-av-tile pd-av-assistant">' + icon('send', sz) + '</div>'; }
    if (kind === 'terminal') { return '<div class="' + cls + ' pd-av-tile pd-av-term">' + icon('terminal', sz) + '</div>'; }
    if (kind === 'phone') { return '<div class="' + cls + ' pd-av-tile pd-av-phone">' + icon('smartphone', sz) + '</div>'; }
    if (kind === 'host') { return '<div class="' + cls + ' pd-av-tile pd-av-host">' + icon('monitor', sz) + '</div>'; }
    return '<div class="' + cls + ' pd-av-tile pd-av-bot">' + icon('bot', sz) + '</div>';
  }
  function tileHtml(name, color) { return '<span class="pd-tile" style="background:' + color + '">' + icon(name, 16) + '</span>'; }

  /* ---------- 状态 ---------- */
  var host = null;               // 电脑端状态（设置页用）
  var sessions = [];             // 会话列表，与手机端相同
  var logs = {};                 // 会话 ID → { events, last, loaded }
  var unread = load('pd.unread', {});
  var hidden = load('pd.hidden', {});
  var hiddenSess = load('pd.hiddenSessions', {});   // 只在电脑端删除的会话，手机端不受影响
  var query = '';
  var selMode = false, selected = {};   // 批量清理：是否在多选、已勾选的会话
  var pending = [];              // 当前会话待发送的附件 { name, path }
  var providerNames = {};        // 供应商 ID → 名称（标题栏显示）
  var shownRequests = {};
  var pairInfo = null, pairTimer = null, wsSig = '';

  /** route：#chat/会话、#files、#settings/分区、#pair */
  function route() {
    var h = location.hash.replace(/^#/, '');
    if (h === 'pair') { return { page: 'pair' }; }
    var m = /^settings\/?(\w*)/.exec(h);
    if (m) { return { page: 'settings', section: m[1] || 'overview' }; }
    if (h === 'phone' || h === 'files') { return { page: 'phone' }; }
    m = /^tools\/?(\w*)/.exec(h);
    if (m) { return { page: 'tools', sub: m[1] || 'clip' }; }
    m = /^contacts\/?(.*)$/.exec(h);
    if (m) { return { page: 'contacts', id: decodeURIComponent(m[1] || '') }; }
    m = /^doc\/([^/]+)\/([^?]+)(\?ask)?$/.exec(h);
    if (m) {
      try { return { page: 'chat', ws: decodeURIComponent(m[1]), file: decodeURIComponent(m[2]), ask: !!m[3] }; } catch (_) {}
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
      case 'msg.done': case 'approval.request': case 'error': return true;
      case 'msg.user': return e.session === 'assistant';
      case 'file': return d.direction === 'up';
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
      case 'msg.done': s.preview = oneLine(d.text, 60); s.updatedAt = at; break;
      case 'approval.request': s.preview = pdT('待确认：') + oneLine(d.summary, 50); s.updatedAt = at; break;
      case 'error': s.preview = pdT('出错：') + oneLine(d.message, 50); s.updatedAt = at; break;
      case 'diff.summary': s.preview = pdT('已完成：改动了 ') + (d.files || []).length + pdT(' 个文件'); s.updatedAt = at; break;
      case 'file': s.preview = (isImage(d.name) ? pdT('[图片] ') : pdT('[文件] ')) + d.name; s.updatedAt = at; break;
      case 'session.model': s.model = d.model; break;
    }
  }

  function loadSessions() {
    return api('GET', P + '/api/sessions').then(function (list) {
      sessions = list || [];
      renderList();
      if (route().page === 'chat') { renderHead(); }
    });
  }

  /** loadLog：会话最近的记录 */
  function loadLog(id) {
    var lg = logs[id] || (logs[id] = { events: [], last: 0, loaded: false });
    if (lg.loaded && id !== 'assistant') { return Promise.resolve(lg); }
    var seen = lg.last;
    return api('GET', P + '/api/sessions/' + encodeURIComponent(id) + '/events?before=' + Number.MAX_SAFE_INTEGER + '&limit=2000').then(function (evs) {
      if (id === 'assistant' && lg.last === seen) { lg.events = []; lg.last = 0; }
      (evs || []).sort(function (a, b) { return a.seq - b.seq; }).forEach(function (e) {
        if (e.type === 'history.cleared' && e.seq > lg.last) { lg.events = []; }
        if (e.seq > lg.last) { lg.events.push(e); lg.last = e.seq; }
      });
      lg.loaded = true;
      return lg;
    });
  }

  /**
   * buildItems：事件合成聊天条目（与手机端 ChatLog 规则一致）
   *
   * 流式片段合并为一条回复，工具开始与结束合并为一张卡片，审批请求与结果合并。
   */
  function buildItems(events) {
    var items = [], by = {};
    function add(key, it) { it.at = it.at || 0; items.push(it); if (key) { by[key] = it; } }
    events.forEach(function (e) {
      var d = e.data || {}, cur;
      var base = { seq: e.seq, at: e.createdAt };
      switch (e.type) {
        case 'msg.user':
          // 新一轮开始：之前的回复与思考不再续写（有的 Agent 重启后编号从头开始，避免新回复并进旧气泡）
          if (!d.queued) { Object.keys(by).forEach(function (k) { if (k.indexOf('m:') === 0 || k.indexOf('t:') === 0) { delete by[k]; } }); }
          add(null, Object.assign(base, { t: 'user', text: d.text || '', attachments: d.attachments || [], skills: d.skills || [], queued: !!d.queued, phone: e.session === 'assistant' }));
          break;
        case 'msg.host':
          add(null, Object.assign(base, { t: 'host', text: d.text || '' }));
          break;
        case 'msg.delta':
          cur = by['m:' + d.id];
          if (cur) { cur.text += d.text || ''; } else { add('m:' + d.id, Object.assign(base, { t: 'agent', text: d.text || '', streaming: true })); }
          break;
        case 'msg.done':
          cur = by['m:' + d.id];
          if (cur) { cur.text = d.text || cur.text; cur.streaming = false; } else { add('m:' + d.id, Object.assign(base, { t: 'agent', text: d.text || '', streaming: false })); }
          break;
        case 'thinking':
          cur = by['t:' + d.id];
          if (!cur) {
            if (d.done && !d.text) { break; }
            cur = Object.assign(base, { t: 'think', text: '', done: false });
            add('t:' + d.id, cur);
          }
          if (d.delta) { cur.text += d.text || ''; } else if (d.text) { cur.text = d.text; }
          if (d.done) { cur.done = true; }
          break;
        case 'tool.start':
          add('tool:' + d.id, Object.assign(base, { t: 'tool', name: d.name, kind: d.kind, summary: d.summary || d.name, input: d.input || {}, output: '', done: false, error: false }));
          break;
        case 'tool.end':
          cur = by['tool:' + d.id];
          if (cur) { cur.output = d.output || ''; cur.error = !!d.isError; cur.done = true; }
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
        case 'error':
          add(null, Object.assign(base, { t: 'sys', text: d.message, error: true, retryable: !!d.retryable }));
          break;
        case 'system':
          if (d.text) { add(null, Object.assign(base, { t: 'sys', text: d.text })); }
          break;
        case 'file':
          add(null, Object.assign(base, { t: 'file', up: d.direction === 'up', name: d.name, size: d.size, path: d.path }));
          break;
      }
    });
    var hid = hidden[events.length && events[0].session] || [];
    return items.filter(function (it) { return hid.indexOf(it.seq) < 0; });
  }

  /* ---------- 实时通道 ---------- */
  var sock = null, sockRetry = 1, refreshTimer = null;

  function connect() {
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
        refreshPins();
        return;
      }
      onEvent(m);
    };
    ws.onclose = function () {
      if (sock !== ws) { return; }
      sock = null;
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
      } else if (e.type === 'document.pins') {
        refreshPins();
      } else if (e.type === 'library.changed') {
        PDX.onLibraryChanged(e.data);
      } else if (e.type === 'session.preview' && e.data) {
        var s0 = session(e.data.session);
        if (s0) { s0.preview = e.data.preview; renderList(); }
      }
      return;
    }
    var lg = logs[e.session];
    if (lg && lg.loaded) {
      if (e.seq <= lg.last) { return; }
      if (e.type === 'history.cleared') { lg.events = []; }
      lg.events.push(e);
      lg.last = e.seq;
    }
    var s = session(e.session);
    if (!s) { clearTimeout(refreshTimer); refreshTimer = setTimeout(loadSessions, 300); return; }
    summarize(s, e);
    if (e.type === 'history.cleared') { setUnread(e.session, 0); }
    var r = route();
    var viewing = r.page === 'chat' && r.sid === e.session && document.visibilityState === 'visible';
    if (countsUnread(e)) { unhideSession(e.session); }
    if (countsUnread(e) && !viewing) { setUnread(e.session, (unread[e.session] || 0) + 1); }
    scheduleList();
    if (r.page === 'chat' && r.sid === e.session) { scheduleChat(); if (e.type === 'state' || e.type === 'session.model') { renderHead(); } }
  }

  // 流式片段频繁，合并到下一帧再重绘
  var listFrame = 0, chatFrame = 0;
  function scheduleList() { if (!listFrame) { listFrame = requestAnimationFrame(function () { listFrame = 0; renderList(); renderRail(); }); } }
  function scheduleChat() { if (!chatFrame) { chatFrame = requestAnimationFrame(function () { chatFrame = 0; renderMsgs(false); }); } }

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

  PDX.init({
    api: api, toast: toast, esc: esc, icon: icon, modal: modal, closeModal: closeModal, confirmBox: confirmBox, copyText: copyText, load: load, save: save,
    popMenu: popMenu, fmtSize: fmtSize, listTime: listTime, oneLine: oneLine, tile: tileHtml, title: title, modalRoot: modalRoot,
    host: function () { return host; }, sessions: function () { return sessions; }, session: session, route: route, lastUserText: lastUserText,
    go: function (h) { location.hash = h; },
    redrawMain: redrawMain, redrawList: function () { renderList(); },
    redrawAll: function () { renderRail(); renderList(); renderMain(); },
    onCreated: function (s) { sessions.push(s); unhideSession(s.id); location.hash = 'chat/' + encodeURIComponent(s.id); },
    removeSession: function (id) { sessions = sessions.filter(function (x) { return x.id !== id; }); location.hash = 'chat'; }
  });

  /* ---------- 整体布局 ---------- */

  /**
   * render：按路由绘制三栏
   *
   * 处理流程：
   * 1、配对页单独占满窗口（独立的配对窗口使用）
   * 2、其余为图标栏 + 列表 + 内容，各部分可单独刷新
   */
  function render() {
    var r = route();
    // 1、配对
    if (r.page === 'pair') {
      app.innerHTML = '<div class="pd-pair">' + pairBody() + '</div>';
      return;
    }
    // 2、三栏
    app.innerHTML = pdH('<div class="pd-shell"><nav class="pd-rail" id="rail"></nav><aside class="pd-list" id="list"></aside><div class="pd-resizer" id="resizer" title="拖动调整宽度"></div><main class="pd-main" id="main"></main></div>');
    renderRail();
    renderList();
    renderMain();
  }

  function renderRail() {
    var el = document.getElementById('rail');
    if (!el) { return; }
    var r = route(), n = totalUnread();
    var btn = function (go, ic, label, active, badge) {
      return '<button class="pd-rail-btn' + (active ? ' active' : '') + '" data-go="' + go + '" title="' + label + '" aria-label="' + label + '">' + icon(ic, 19) +
        (badge ? '<span class="pd-badge">' + (badge > 99 ? '99+' : badge) + '</span>' : '') + '</button>';
    };
    el.innerHTML = pdH('<button class="pd-me" data-act="av-open" data-key="me" data-title="设置我的头像" title="点击更换我的头像" aria-label="我的头像">') + (PDX.avatarHtml('host') || icon('monitor', 17)) + '</button>' +
      btn('chat', 'message-circle', pdT('消息'), r.page === 'chat', n) +
      btn('contacts', 'users-round', pdT('通讯录'), r.page === 'contacts', 0) +
      btn('tools', 'toolbox', pdT('工具箱'), r.page === 'tools' || r.page === 'phone', 0) +
      '<div class="pd-rail-gap"></div>' +
      pdH('<button class="pd-rail-btn" data-act="pair" title="配对新手机" aria-label="配对新手机">') + icon('smartphone', 18) + '</button>' +
      btn('settings', 'menu', pdT('设置'), r.page === 'settings', 0);
  }

  /** listWidthKey：左侧列表宽度的保存位置（设置页与其他页各记一份） */
  function listWidthKey() { return route().page === 'settings' ? 'pd.listw.narrow' : 'pd.listw'; }

  // 拖动中间的分隔条调整左右宽度
  document.addEventListener('mousedown', function (e) {
    if (!e.target.closest || !e.target.closest('#resizer')) { return; }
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
    }
  });

  function renderList() {
    var el = document.getElementById('list');
    if (!el) { return; }
    var r = route();
    el.classList.toggle('narrow', r.page === 'settings');
    var lw = load(listWidthKey(), 0);
    el.style.width = lw ? lw + 'px' : '';
    if (r.page === 'chat') {
      var body = document.getElementById('rows');
      if (!body || el.dataset.sel !== (selMode ? '1' : '')) {
        el.dataset.sel = selMode ? '1' : '';
        el.innerHTML = '<div class="pd-list-top"><label class="pd-search">' + icon('search', 14) + pdH('<input id="search" placeholder="搜索" value="') + esc(query) + '"></label>' +
          (selMode ? '' : '<div class="pd-list-acts">' +
          pdH('<button class="pd-icon-btn" data-act="history-menu" title="整理历史会话" aria-label="整理历史会话">') + icon('list-filter', 16) + '</button>' +
          pdH('<button class="pd-icon-btn" data-act="sel-start" title="批量清理" aria-label="批量清理">') + icon('list-checks', 16) + '</button>' +
          pdH('<button class="pd-icon-btn pd-btn-new" data-act="new" title="新建会话" aria-label="新建会话">') + icon('plus', 16) + '</button></div>') +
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
      el.innerHTML = pdH('<div class="pd-list-top"><button class="pd-icon-btn" data-go="tools" title="返回工具箱" aria-label="返回工具箱">') + icon('chevron-left', 18) + pdH('</button><div class="pd-list-title">工作区</div></div><div class="pd-list-body">') + fsRows() + '</div>';
    } else if (r.page === 'contacts' || r.page === 'tools') {
      var keep = document.activeElement && document.activeElement.id === 'contact-search';
      el.innerHTML = PDX.listHtml(r);
      if (keep) { var cs = document.getElementById('contact-search'); if (cs) { cs.focus(); cs.setSelectionRange(cs.value.length, cs.value.length); } }
    } else {
      el.innerHTML = pdH('<div class="pd-list-top"><div class="pd-list-title">设置</div></div><div class="pd-list-body">') + SETTINGS.map(function (s) {
        return '<button class="pd-row' + (r.section === s[0] ? ' active' : '') + '" style="height:40px" data-go="settings/' + s[0] + '">' +
          '<span style="color:' + (r.section === s[0] ? 'inherit' : 'var(--pd-text-3)') + '">' + icon(s[2], 16) + '</span><span class="pd-row-title">' + s[1] + '</span></button>';
      }).join('') + '</div>';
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
    var el = document.getElementById('main');
    if (!el) { return; }
    var r = route();
    if (r.page !== 'chat') { PDX.detachTerminal(); }
    if (r.page === 'chat') { if (r.file) { renderDocument(r); } else { documentView = null; renderChat(); } }
    else if (r.page === 'phone') { el.innerHTML = fsMain(); }
    else if (r.page === 'contacts' || r.page === 'tools') { PDX.ensure(r); el.innerHTML = PDX.mainHtml(r); }
    else { el.innerHTML = settingsMain(r.section); if (r.section === 'security') { loadAudit(); } }
  }

  var pins = [], historyGroup = load('pd.historyGroup', 'recent'), oldestFirst = load('pd.oldestFirst', false);
  var documentView = null;

  function documentURL(ws, file) {
    return 'doc/' + encodeURIComponent(ws) + '/' + encodeURIComponent(file);
  }

  function documentBase(ws) { return P + '/api/ws/' + encodeURIComponent(ws); }
  function documentQuery(file) { return '?path=' + encodeURIComponent(file); }
  function documentName(file) { return file.split('/').pop(); }
  function workspaceLabel(id) {
    var ws = wsById(id);
    return ws ? ws.name : id === 'computer' ? pdT('此电脑') : pdT('未分组');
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
      if (view && button) { button.innerHTML = pinLabel(view.ws, view.file); }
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
      var go = p.isDir ? 'phone?ws=' + encodeURIComponent(p.workspaceId) + '&path=' + encodeURIComponent(p.path) : documentURL(p.workspaceId, p.path);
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
        return documentRequest(view, 'GET', view.history[0].id).then(function (chat) { view.chat = chat; });
      }
    });
  }

  function documentLabel(c) { return c.title || pdT('新建对话'); }

  function runDocument(view, job) {
    if (!view || view.busy) { return; }
    view.busy = true;
    view.error = '';
    view.needsModel = false;
    renderDocumentChat(view);
    Promise.resolve().then(job).catch(function (er) {
      view.error = er.message;
      view.needsModel = er.code === 'document_ai_not_configured';
    }).finally(function () {
      view.busy = false;
      renderDocumentChat(view);
    });
  }

  function renderDocument(r) {
    var main = document.getElementById('main');
    var view = documentView;
    if (!view || view.ws !== r.ws || view.file !== r.file) {
      view = documentView = { ws: r.ws, file: r.file, history: [], chat: null, busy: false, draft: '' };
    }
    var previousSource = view.source;
    var readOnly = (wsById(view.ws) || {}).readOnly || (host && !host.config.features.fileEdit);
    main.innerHTML = '<header class="pd-head"><div class="pd-head-main"><div class="pd-head-title">' + esc(documentName(view.file)) +
      '</div><div class="pd-head-sub">' + esc(workspaceLabel(view.ws)) + '</div></div><div class="pd-head-acts">' +
      (r.ask ? '<button class="pd-btn" data-go="' + esc(documentURL(view.ws, view.file)) + '">' + icon('arrow-left', 16) + esc(pdT('返回')) + '</button>' : '<button class="pd-btn" id="doc-pin" data-act="doc-pin">' + pinLabel(view.ws, view.file) + '</button>') +
      (TEXT_EXT.test(view.file) && !readOnly && wsById(view.ws) ? '<button class="pd-btn" data-act="doc-edit">' +
        icon('pencil', 16) + esc(pdT('编辑')) + '</button>' : '') +
      (!r.ask ? '<button class="pd-btn" data-go="' + esc(documentURL(view.ws, view.file) + '?ask') + '">' + icon('messages-square', 16) + esc(pdT('问文档')) + '</button>' : '') +
      '</div></header>' + (r.ask ? '<section id="doc-chat" class="pd-doc-chat pd-doc-chat-full"></section>' : '<section id="doc-source" class="pd-doc-source"></section>');
    if (!r.ask) {
      if (previousSource) { main.querySelector('#doc-source').replaceWith(previousSource); }
      else { view.source = main.querySelector('#doc-source'); renderDocumentPreview(view); }
      return;
    }
    renderDocumentChat(view);
    if (!view.loaded) {
      view.loaded = true;
      runDocument(view, function () { return loadDocumentHistory(view, true); });
    }
  }


  function renderDocumentChat(view) {
    var el = document.getElementById('doc-chat');
    if (!el || !documentActive(view)) { return; }
    var c = view.chat, limit = c ? c.maxTurns : 50, count = c ? c.turns.length : 0;
    var turns = (c ? c.turns : []).concat(view.pending ? [view.pending] : []);
    var disabled = view.busy ? ' disabled' : '';
    var open = Array.from(el.querySelectorAll('.pd-doc-reasoning[open]'), function (detail) { return detail.dataset.turn; });
    el.innerHTML = pdH('<div class="pd-doc-toolbar"><label for="doc-history">文档对话</label><select class="pd-input" id="doc-history"') + disabled + '>' +
      (c ? '' : pdH('<option value="">尚无对话</option>')) + view.history.map(function (chat) {
        return '<option value="' + esc(chat.id) + '"' + (c && c.id === chat.id ? ' selected' : '') + '>' + esc(documentLabel(chat)) + '</option>';
      }).join('') + pdH('</select><button class="pd-icon-btn" data-act="doc-new" title="新建对话" aria-label="新建对话"') + disabled + '>' + icon('plus', 18) + '</button>' +
      (c ? pdH('<button class="pd-icon-btn" data-act="doc-settings" title="对话设置" aria-label="对话设置"') + disabled + '>' + icon('settings', 17) + '</button>' +
        pdH('<button class="pd-icon-btn" data-act="doc-delete" title="删除对话" aria-label="删除对话"') + disabled + '>' + icon('trash', 16) + '</button>' : '') +
      '</div><div class="pd-doc-scroll" id="doc-msgs">' + (turns.length ? turns.map(function (turn, i) {
        return '<div class="pd-doc-question">' + esc(turn.question) + '</div>' +
          (turn.reasoning || turn === view.pending ? '<details class="pd-doc-reasoning" data-turn="' + i + '"' +
            (open.includes(String(i)) ? ' open' : '') + (turn.reasoning ? '' : ' hidden') + (turn === view.pending ? ' data-pending' : '') +
            '><summary>' + esc(pdT('模型思考')) + '</summary><div>' + esc(turn.reasoning || '') + '</div></details>' : '') +
          '<div class="pd-md pd-doc-answer' + (turn === view.pending ? ' pd-doc-pending' : '') + '">' +
          (turn === view.pending ? esc(turn.answer) : md(turn.answer)) + '</div>';
      }).join('') : '<div class="pd-empty">' + (view.busy ? pdT('正在处理…') : pdT('输入关于这份文档的问题')) + '</div>') +
      '</div><div class="pd-doc-compose">' + (view.error ? '<div class="pd-warn" role="alert">' + esc(view.error) + (view.needsModel ?
        '<button class="pd-btn" data-go="settings/documentAI">' + esc(pdT('设置文档 AI')) + '</button>' : '') + '</div>' : '') +
      '<textarea class="pd-input" id="doc-input" rows="2" maxlength="4000" placeholder="' + (count < limit ? pdT('问这份文档…') : pdT('已达到上限，请新建对话')) + '"' +
      (count >= limit || view.busy ? ' disabled' : '') + '>' + esc(view.draft) + '</textarea><div class="pd-doc-send"><span class="pd-muted">' + count + ' / ' + limit +
      '</span><button class="pd-btn pd-btn-primary" data-act="doc-send"' + (count >= limit || view.busy ? ' disabled' : '') + '>' +
      icon('send', 16) + pdH('发送</button></div></div>');
    var msgs = document.getElementById('doc-msgs');
    msgs.scrollTop = msgs.scrollHeight;
    if (count) { mermaidScan(); }
  }

  function renderDocumentPreview(view) {
    var el = view.source;
    if (!el || !documentActive(view)) { return; }
    var raw = documentBase(view.ws) + '/file' + documentQuery(view.file);
    el.innerHTML = '<div class="pd-doc-toolbar"><a class="pd-btn" href="' + esc(raw + '&download=1') + '">' +
      icon('download', 16) + pdH('下载</a>') + '</div><div id="doc-preview-body" class="pd-doc-preview-body"></div>';
    var body = document.getElementById('doc-preview-body');
    if (isImage(view.file)) {
      body.innerHTML = '<img class="pd-doc-image" alt="' + esc(documentName(view.file)) + '" src="' + esc(raw) + '">';
      return;
    }
    body.textContent = pdT('正在读取…');
    var source = documentBase(view.ws) + '/document-source' + documentQuery(view.file);
    api('GET', source).then(function (result) {
      if (/\.(md|markdown)$/i.test(view.file)) {
        body.innerHTML = '<div class="pd-md">' + md(result.text) + '</div>';
        mermaidScan();
      } else { body.innerHTML = '<pre>' + esc(result.text) + '</pre>'; }
    }).catch(function (er) { body.textContent = er.message; });
  }

  function createDocumentChat(view) {
    return documentRequest(view, 'POST', '', '', { maxTurns: 50 }).then(function (chat) {
      view.chat = chat;
      return loadDocumentHistory(view, false);
    });
  }

  async function streamDocumentQuestion(view, question) {
    var url = documentBase(view.ws) + '/document-chats/' + encodeURIComponent(view.chat.id) + '/turns' + documentQuery(view.file);
    var controller = new AbortController();
    var timeout = setTimeout(function () { controller.abort(); }, 125000);
    try {
      var response = await fetch(url, {
        method: 'POST', credentials: 'same-origin', signal: controller.signal,
        headers: { 'Content-Type': 'application/json', 'Accept': 'text/event-stream' },
        body: JSON.stringify({ question: question })
      });
      if (!response.ok) {
        var error = await response.json().catch(function () { return {}; });
        throw Object.assign(new Error(pdT(error.message || '无法打开文档对话')), { code: error.code });
      }
      if (!(response.headers.get('Content-Type') || '').includes('text/event-stream')) { return response.json(); }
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
                if (event === 'done') { return value; }
                if (event === 'error') { throw Object.assign(new Error(PdI18n.error(value.message)), { code: value.code }); }
                if (event === 'reasoning' || event === 'answer') {
                  view.pending[event] += value;
                  if (documentActive(view) && route().ask) {
                    var messages = document.getElementById('doc-msgs');
                    if (messages) {
                      var follow = messages.scrollHeight - messages.scrollTop - messages.clientHeight < 120;
                      var pane = event === 'answer' ? messages.querySelector('.pd-doc-pending') : messages.querySelector('.pd-doc-reasoning[data-pending]');
                      if (pane && event === 'reasoning') { pane.hidden = false; pane = pane.lastElementChild; }
                      if (pane) { pane.textContent = view.pending[event]; }
                      if (follow) { messages.scrollTop = messages.scrollHeight; }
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
      if (error.name === 'AbortError') { throw new Error(pdT('文档模型请求超时')); }
      throw error;
    } finally { clearTimeout(timeout); }
  }

  function sendDocumentQuestion(view) {
    var input = document.getElementById('doc-input');
    var question = input && input.value.trim();
    if (!view || !question || view.busy) { return; }
    view.draft = input.value;
    view.pending = { question: question, answer: '', reasoning: '' };
    runDocument(view, function () {
      return (view.chat ? Promise.resolve() : createDocumentChat(view)).then(function () {
        return streamDocumentQuestion(view, question);
      }).then(function (chat) { view.chat = chat; view.draft = ''; }).finally(function () { view.pending = null; });
    });
  }

  function documentSettings(view) {
    var c = view.chat;
    if (!c) { return; }
    modal(pdT('对话设置'), pdH('<div class="pd-field"><label for="doc-title">对话名称</label><input id="doc-title" class="pd-input" maxlength="100" value="') + esc(c.title) +
      pdH('"></div><div class="pd-field"><label for="doc-limit">最大对话轮数（1–50）</label><input id="doc-limit" class="pd-input" type="number" min="1" max="50" value="') +
      c.maxTurns + '"></div>', pdH('<button class="pd-btn" data-act="modal-close">取消</button><button class="pd-btn pd-btn-primary" data-act="doc-settings-save">保存</button>'));
  }

  function documentAction(act, t) {
    var view = documentView;
    if (act === 'doc-unpin') { toggleFilePin(t.dataset.ws, t.dataset.path, false); return true; }
    if (act === 'doc-file-pin') { toggleFilePin(t.dataset.ws, t.dataset.path, !pinnedFile(t.dataset.ws, t.dataset.path), t.dataset.dir === '1').then(function () {
      if (t.isConnected) { t.innerHTML = pinLabel(t.dataset.ws, t.dataset.path); }
    }); return true; }
    if (!view || !documentActive(view) || act.indexOf('doc-') !== 0) { return false; }
    switch (act) {
      case 'doc-pin': toggleFilePin(view.ws, view.file, !pinnedFile(view.ws, view.file)); break;
      case 'doc-edit': editTextFile(view.file, view.ws); break;
      case 'doc-send': sendDocumentQuestion(view); break;
      case 'doc-new': runDocument(view, function () { return createDocumentChat(view); }); break;
      case 'doc-settings': documentSettings(view); break;
      case 'doc-settings-save':
        var limit = Number(document.getElementById('doc-limit').value);
        var title = document.getElementById('doc-title').value;
        if (!Number.isInteger(limit) || limit < 1 || limit > 50) { toast(pdT('请输入 1 到 50 之间的整数')); break; }
        closeModal();
        runDocument(view, function () {
          return documentRequest(view, 'PATCH', view.chat.id, '', { maxTurns: limit, title: title }).then(function (c) {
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
      el.innerHTML = PDX.terminalHtml(s);
      PDX.attachTerminal(s);
      return;
    }
    if (!s) {
      el.innerHTML = '<div class="pd-empty-main"><div class="pd-empty-box">' +
        '<div class="pd-empty-ico">' + icon('message-circle', 22) + '</div>' +
        '<div class="pd-empty-title">' + esc(pdT('开始对话')) + '</div>' +
        '<div class="pd-empty-acts"><button class="pd-btn pd-btn-primary" data-act="new">' + icon('plus', 15) + esc(pdT('新建会话')) + '</button></div>' +
        '</div></div>';
      return;
    }
    var composer = s.kind === 'terminal' ? pdH('<div class="pd-sys" style="margin:16px">终端请在手机上使用</div>') :
      '<div class="pd-composer pd-drop"><div class="pd-tools">' +
      pdH('<button class="pd-icon-btn" data-act="attach" title="发送文件" aria-label="发送文件">') + icon('folder', 20) + '</button>' +
      pdH('<button class="pd-icon-btn" data-act="attach-image" title="发送图片" aria-label="发送图片">') + icon('image', 20) + '</button>' +
      pdH('<button class="pd-icon-btn" data-act="prompt-pick" title="提示词" aria-label="提示词">') + icon('book-marked', 20) + '</button>' +
      (isAgent(s) ? pdH('<button class="pd-icon-btn" data-act="interrupt" title="打断" aria-label="打断"') + (s.state === 'running' || s.state === 'awaiting' ? '' : ' disabled') + '>' + icon('square', 18) + '</button>' : '') +
      '</div><div class="pd-cmds" id="cmds" hidden></div><div class="pd-pending" id="chosen"></div><div class="pd-pending" id="pending"></div><textarea id="input" placeholder="' + (isAgent(s) ? pdT('输入 / 查看指令') : '') + '"></textarea>' +
      pdH('<div class="pd-composer-foot"><span class="pd-hint">Enter 发送，Shift + Enter 换行；可直接粘贴或拖入图片、文件</span>') +
      pdH('<button class="pd-btn pd-btn-primary" id="send" data-act="send" disabled>发送</button></div>') +
      '<input type="file" id="file-any" class="pd-file-input" multiple tabindex="-1" aria-hidden="true"><input type="file" id="file-img" class="pd-file-input" accept="image/*" multiple tabindex="-1" aria-hidden="true"></div>';
    el.innerHTML = pdH('<header class="pd-head" id="head"></header><div class="pd-msgs" id="msgs"><div class="pd-empty">正在加载…</div></div>') + composer;
    renderHead();
    renderPending();
    renderChosen();
    // 接入过电脑上的会话时，补上电脑上新增的对话
    if (isAgent(s)) { api('POST', P + '/api/sessions/' + encodeURIComponent(s.id) + '/sync').catch(function () {}); }
    var draft = load('pd.draft', {})[s.id];
    var input = document.getElementById('input');
    if (input) { input.value = draft || ''; syncSend(); input.focus(); }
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
    } else if (s.kind === 'assistant') {
      var phones = host ? host.devices.filter(function (d) { return d.online && !d.revoked; }) : [];
      sub.push(phones.length ? pdT('手机在线') : pdT('手机不在线，消息会在手机上线后送达'));
    }
    el.innerHTML = '<div class="pd-head-main"><div class="pd-head-title">' + esc(title(s)) + '</div>' + (sub.length ? '<div class="pd-head-sub">' + esc(sub.join(' · ')) + '</div>' : '') + '</div>' +
      '<div class="pd-head-acts">' + (isAgent(s) ? pdH('<button class="pd-icon-btn" data-act="head-model" title="模型与供应商" aria-label="模型与供应商">') + icon('cpu', 18) + '</button>' +
      ((s.kind === 'claude' || s.kind === 'codex') ? '<button class="pd-icon-btn" data-act="head-skills" title="Skills" aria-label="Skills">' + icon('sparkles', 18) + '</button>' : '') +
      '<button class="pd-icon-btn" data-act="head-mute" title="' + (s.muted ? pdT('打开提醒') : pdT('关闭提醒')) + '" aria-label="' + (s.muted ? pdT('打开提醒') : pdT('关闭提醒')) + '">' + icon(s.muted ? 'bell-off' : 'bell', 18) + '</button>' : '') +
      PDX.presetHeadHtml(s) +
      pdH('<button class="pd-icon-btn" data-act="chat-more" title="更多" aria-label="更多">') + icon('menu', 18) + '</button></div>';
  }

  /** renderMsgs：重绘消息；原本在底部或首次打开时滚到底部 */
  function renderMsgs(first) {
    var el = document.getElementById('msgs');
    var sid = route().sid, lg = logs[sid];
    if (!el || !lg || !lg.loaded) { return; }
    var bottom = first || el.scrollHeight - el.scrollTop - el.clientHeight < 80;
    var items = buildItems(lg.events.length ? lg.events : [{ session: sid }]);
    var s = session(sid);
    var out = '', lastAt = 0;
    items.forEach(function (it) {
      if (it.at && it.at - lastAt > 5 * 60 * 1000) { out += '<div class="pd-msg-time">' + chatTime(it.at) + '</div>'; }
      if (it.at) { lastAt = it.at; }
      out += itemHtml(it, s);
    });
    el.innerHTML = out || '<div class="pd-empty">' + (s && s.kind === 'assistant' ? pdT('发一条消息或拖入文件，手机上的文件传输助手马上就能收到') : pdT('还没有消息')) + '</div>';
    if (bottom) { el.scrollTop = el.scrollHeight; }
    Array.prototype.forEach.call(el.querySelectorAll('img'), function (img) {
      if (!img.complete) { img.addEventListener('load', function () { if (bottom) { el.scrollTop = el.scrollHeight; } }, { once: true }); }
    });
    if (unread[sid] && document.visibilityState === 'visible') { setUnread(sid, 0); renderList(); renderRail(); }
  }

  /** itemHtml：一条消息；「我」在右侧，Agent 与手机在左侧 */
  function itemHtml(it, s) {
    var mine, body, who;
    var agentKind = s ? s.kind : '';
    switch (it.t) {
      case 'user':
        mine = !it.phone;
        body = '<div class="pd-bubble plain">' + esc(it.text) + '</div>' +
          (it.attachments.length ? '<div class="pd-attach">' + it.attachments.map(function (a) { return '<span>' + esc(a.split('/').pop()) + '</span>'; }).join('') + '</div>' : '') +
          (it.skills && it.skills.length ? '<div class="pd-attach">' + it.skills.map(function (k) { return '<span>' + icon('sparkles', 12) + esc(k) + '</span>'; }).join('') + '</div>' : '') +
          (it.queued ? pdH('<div class="pd-queued">排队中，Agent 空闲后发送</div>') : '');
        who = mine ? 'host' : 'phone';
        break;
      case 'host':
        mine = true; who = 'host';
        body = '<div class="pd-bubble plain">' + esc(it.text) + '</div>';
        break;
      case 'agent':
        mine = false; who = agentKind;
        body = '<div class="pd-bubble pd-md">' + md(it.text) + (it.streaming ? ' <span class="pd-muted">▍</span>' : '') + '</div>';
        break;
      case 'think':
        return '<div class="pd-msg" data-seq="' + it.seq + '"><div style="width:var(--pd-chat-avatar)"></div><div class="pd-msg-body"><details class="pd-think"><summary>' + icon('brain', 14) + (it.done ? pdT('思考过程') : pdT('正在思考…')) + '</summary><pre>' + esc(it.text) + '</pre></details></div></div>';
      case 'tool':
        var input = it.input && typeof it.input.command === 'string' && Object.keys(it.input).length <= 2 ? it.input.command : JSON.stringify(it.input, null, 2);
        return '<div class="pd-msg" data-seq="' + it.seq + '"><div style="width:var(--pd-chat-avatar)"></div><div class="pd-msg-body"><details class="pd-tool' + (it.error ? ' err' : '') + '"><summary>' + icon(toolIcon(it.kind), 14) + '<span>' + esc(it.summary) + '</span>' +
          (it.done ? '' : icon('loader', 14)) + '</summary>' + (input && input !== '{}' ? '<pre>' + esc(input) + '</pre>' : '') + (it.output ? '<pre>' + esc(it.output) + '</pre>' : '') + '</details></div></div>';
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
            var name = f.ref ? '<button class="pd-link" data-act="diff-ref" data-ref="' + esc(f.ref) + '" data-path="' + esc(f.path) + pdH('" title="查看改动">') + esc(f.path) + '</button>' :
              f.abs && !gone ? '<button class="pd-link" data-act="diff-open" data-abs="' + esc(f.abs) + '">' + esc(f.path) + '</button>' : '<span>' + esc(f.path) + '</span>';
            var reveal = (f.ref && f.abs && !gone ? '<button class="pd-icon-btn" data-act="diff-open" data-abs="' + esc(f.abs) + pdH('" title="打开文件" aria-label="打开文件">') + icon('file-text', 14) + '</button>' : '') + (f.abs ? '<button class="pd-icon-btn" data-act="diff-reveal" data-abs="' + esc(f.abs) + '" data-gone="' + (gone ? 1 : 0) + pdH('" title="显示所在文件夹" aria-label="显示所在文件夹">') + icon('folder-open', 14) + '</button>' : '');
            var stat = f.binary ? '<span class="pd-muted">' + (f.status === 'added' || f.status === 'A' ? pdT('新建') : gone ? pdT('删除') : pdT('已修改')) + pdH(' · 二进制</span>') :
              '<span class="pd-add">+' + (f.added || 0) + '</span><span class="pd-del">-' + (f.removed || 0) + '</span>';
            return '<div class="pd-diff-row">' + name + stat + reveal + '</div>';
          }).join('') + '</div>';
        break;
      case 'sys':
        return '<div class="pd-sys' + (it.error ? ' err' : '') + '" data-seq="' + it.seq + '">' + esc(it.text) + (it.retryable ? pdH(' <button class="pd-link" data-act="retry">重试</button>') : '') + '</div>';
      case 'file':
        mine = !it.up; who = mine ? 'host' : 'phone';
        body = fileHtml(it);
        break;
      default:
        return '';
    }
    return '<div class="pd-msg' + (mine ? ' mine' : '') + '" data-seq="' + it.seq + '">' + avatarHtml(who, true) + '<div class="pd-msg-body">' + body + '</div></div>';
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
    var src = '/admin/api/assistant/file?seq=' + it.seq;
    if (isImage(it.name)) {
      return '<button class="pd-img" data-act="preview" data-seq="' + it.seq + '" data-name="' + esc(it.name) + '"><img alt="' + esc(it.name) + '" src="' + src + '" loading="lazy"></button>';
    }
    var ext = (/\.(\w+)$/.exec(it.name || '') || ['', 'FILE'])[1].toUpperCase().slice(0, 4);
    var color = { PDF: '#F4524D', DOC: '#2B7BF0', DOCX: '#2B7BF0', XLS: '#1FA463', XLSX: '#1FA463', PPT: '#F07A2B', PPTX: '#F07A2B', ZIP: '#9B6DE0', MD: '#5A6475', TXT: '#5A6475' }[ext] || '#8A94A6';
    return '<div class="pd-file"><div class="pd-file-main"><div style="flex:1;min-width:0"><div class="pd-file-name">' + esc(it.name) + '</div><div class="pd-file-size">' + fmtSize(it.size) + '</div></div>' +
      '<div class="pd-file-ext" style="background:' + color + '">' + esc(ext) + '</div></div>' +
      '<div class="pd-file-foot"><button class="pd-link" data-act="file-open" data-seq="' + it.seq + pdH('">打开</button><button class="pd-link" data-act="file-reveal" data-seq="') + it.seq + pdH('">显示</button></div></div>');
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
    // 指令在电脑端执行（/compact 交给 Agent）
    var cmd = isAgent(s) && !pending.length ? /^\/(\S+)(?:\s|$)/.exec(text.trim()) : null;
    if (cmd && cmd[1] !== 'compact' && CMDS.some(function (c) { return c[0] === '/' + cmd[1].toLowerCase(); })) {
      input.value = '';
      saveDraft(s.id, '');
      syncSend();
      renderCmds();
      runCmd('/' + cmd[1].toLowerCase());
      return;
    }
    input.value = '';
    saveDraft(s.id, '');
    syncSend();
    var p;
    if (s.kind === 'assistant') {
      p = api('POST', '/admin/api/assistant/text', { text: text });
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
    p.catch(function (e) { input.value = text; syncSend(); if (skills && skills.length) { chosenSkills[s.id] = skills; renderChosen(); } toast(e.message); });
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
    modal(pdT('发送给手机'), pdH('<div class="pd-muted" style="font-size:12px;margin-bottom:8px">共 ') + files.length + pdH(' 个文件</div><div class="pd-pick-list">') + files.map(function (f) {
      return '<div class="pd-pick-row" style="cursor:default">' + icon(isImage(f.name) ? 'image' : 'file', 16) + '<span style="flex:1;min-width:0;overflow:hidden;text-overflow:ellipsis;white-space:nowrap">' + esc(f.name) + '</span><span class="pd-muted" style="font-size:12px">' + fmtSize(f.size) + '</span></div>';
    }).join('') + '</div>', pdH('<button class="pd-btn" data-act="modal-close">取消</button><button class="pd-btn pd-btn-primary" data-act="send-files-ok">发送</button>'));
  }

  /** sendFiles：文件传输助手确认后发给手机；Agent 会话先作为附件，随下一条消息发送 */
  function sendFiles(files) {
    var s = session(route().sid);
    if (!s || !files.length) { return; }
    if (s.kind === 'assistant') { confirmSend(files); return; }
    uploadForm('/admin/api/sessions/' + encodeURIComponent(s.id) + '/attach', files).then(function (r) {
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
        case 'sys': return it.text;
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
    if (s.kind !== 'claude' && s.kind !== 'codex') { toast(pdT('只有 Claude Code 与 Codex 可以切换供应商')); return; }
    api('GET', P + '/api/agents/' + s.kind + '/providers').then(function (r) {
      if (!r.available) { toast(pdT('电脑上没有找到 CC Switch')); return; }
      var cur = (r.list || []).filter(function (p) { return p.current; })[0];
      var rows = [{ id: '', name: pdT('跟随电脑当前设置'), host: cur ? pdT('当前：') + cur.name : '' }].concat(r.list || []);
      modal(pdT('模型供应商'), pdH('<div class="pd-muted" style="font-size:12px;margin-bottom:8px">只对这个会话生效，不影响电脑上的其他会话</div><div class="pd-pick-list">') + rows.map(function (p) {
        var on = (s.provider || '') === p.id;
        return '<button class="pd-pick-row' + (on ? ' active' : '') + '" data-act="provider-pick" data-id="' + esc(p.id) + '">' + icon(on ? 'check' : 'server', 16) +
          '<span style="flex:1;min-width:0"><div>' + esc(p.name) + (p.current ? pdH(' <span class="pd-muted" style="font-size:12px">电脑当前</span>') : '') + '</div>' + (p.host ? '<div class="pd-path">' + esc(p.host) + '</div>' : '') + '</span></button>';
      }).join('') + '</div>', pdH('<button class="pd-btn" data-act="modal-close">关闭</button>'));
    }).catch(function (er) { toast(er.message); });
  }

  /** skillsModal：skill 列表；开关控制是否启用，勾选后随下一条消息使用，点名称查看说明 */
  var skillList = [];
  function skillsModal(s) {
    if (s.kind !== 'claude' && s.kind !== 'codex') { toast(pdT('这个 Agent 暂不支持 skill')); return; }
    modal('Skills', pdH('<div class="pd-muted">正在读取…</div>'), pdH('<button class="pd-btn" data-act="modal-close">完成</button>'));
    api('GET', P + '/api/agents/' + s.kind + '/skills?session=' + encodeURIComponent(s.id)).then(function (list) {
      skillList = list || [];
      renderSkills(s);
    }).catch(function (er) { closeModal(); toast(er.message); });
  }
  function renderSkills(s) {
    var chosen = chosenSkills[s.id] || [];
    var scope = { project: pdT('项目'), user: pdT('本机'), system: pdT('自带'), admin: pdT('管理员') };
    modal('Skills', skillList.length ? pdH('<div class="pd-muted" style="font-size:12px;margin-bottom:8px">勾选的 skill 会随下一条消息使用；右侧开关控制是否启用</div><div class="pd-pick-list" style="max-height:420px">') + skillList.map(function (k) {
      var picked = chosen.some(function (c) { return c.path === k.path; });
      return '<div class="pd-pick-row" style="cursor:default">' +
        '<input type="checkbox" class="pd-skill-pick" data-path="' + esc(k.path) + '"' + (picked ? ' checked' : '') + (k.enabled ? '' : ' disabled') + pdH(' aria-label="随下一条消息使用">') +
        '<button class="pd-link" style="flex:1;min-width:0;text-align:left" data-act="skill-view" data-path="' + esc(k.path) + '"><div>' + esc(k.name) + ' <span class="pd-muted" style="font-size:12px">' + (scope[k.scope] || k.scope) + '</span></div>' +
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
          '<span style="flex:1;min-width:0"><div style="display:flex;gap:6px;align-items:baseline"><span style="flex:1;min-width:0;white-space:nowrap;overflow:hidden;text-overflow:ellipsis">' + esc(x.title) + '</span>' + (x.session ? pdH('<span class="pd-muted" style="font-size:12px;flex-shrink:0">已接入</span>') : '') + '</div>' +
          '<div class="pd-path" style="white-space:nowrap;overflow:hidden;text-overflow:ellipsis">' + esc(x.cwd) + ' · ' + listTime(x.updatedAt) + '</div></span></button>';
      }).join('') + '</div>' : pdH('<div class="pd-muted">电脑上没有找到 Claude Code 或 Codex 的会话</div>'), pdH('<button class="pd-btn" data-act="modal-close">取消</button>'));
    }).catch(function (er) { closeModal(); toast(er.message); });
  }

  /** importExternal：接入电脑上的会话；目录还不是工作区时先确认添加 */
  function importExternal(x) {
    if (x.session) { closeModal(); unhideSession(x.session); location.hash = 'chat/' + encodeURIComponent(x.session); return; }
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

  /** diffModal：查看本轮某个文件的改动 */
  function diffModal(sid, ref, path) {
    api('GET', P + '/api/sessions/' + encodeURIComponent(sid) + '/diff?ref=' + encodeURIComponent(ref)).then(function (r) {
      var lines = String((r && r.diff) || '').split('\n').map(function (l) {
        var cls = /^(\+\+\+|---)/.test(l) ? 'pd-diff-meta' : l[0] === '+' ? 'pd-diff-add' : l[0] === '-' ? 'pd-diff-del' : l.indexOf('@@') === 0 ? 'pd-diff-hunk' : '';
        return '<div class="' + cls + '">' + (esc(l) || '&nbsp;') + '</div>';
      }).join('');
      modalRoot.innerHTML = pdH('<div class="pd-scrim"><div class="pd-dialog pd-dialog-wide" role="dialog" aria-modal="true" aria-label="改动">') +
        '<div class="pd-dialog-head"><div class="pd-dialog-title">' + esc(path) + pdH('</div><button class="pd-icon-btn" data-act="modal-close" aria-label="关闭">') + icon('x', 18) + '</button></div>' +
        '<div class="pd-modal-body"><div class="pd-diff-text">' + lines + '</div></div></div></div>';
    }).catch(function (er) { toast(er.message); });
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
  var ph = { kind: '', ws: '', dev: '', phones: null, path: '', entries: [], root: '', readOnly: false, error: '', loading: false, etag: '' };
  var TEXT_EXT = /\.(txt|md|markdown|json|js|ts|jsx|tsx|go|py|dart|java|kt|swift|c|h|cpp|rs|rb|php|sh|yaml|yml|toml|ini|conf|cfg|csv|log|xml|html|css|scss|sql|env)$/i;

  function wsById(id) { return ((host && host.workspaces) || []).filter(function (w) { return w.id === id; })[0]; }
  function wsBase() { return P + '/api/ws/' + encodeURIComponent(ph.ws); }
  function isWsSrc() { return ph.kind === 'ws'; }
  function fsReady() { return !!(isWsSrc() ? ph.ws : ph.dev) && !ph.error; }
  function fsName() {
    if (isWsSrc()) { var w = wsById(ph.ws); return w ? w.name : pdT('工作区'); }
    return pdT('手机文件');
  }

  /** fsRows：左侧列表——电脑的工作区与在线的手机 */
  function fsRows() {
    var wss = (host && host.workspaces) || [];
    var out = pdH('<div class="pd-list-sec">电脑</div>');
    out += wss.length ? wss.map(function (w) {
      return '<button class="pd-row' + (isWsSrc() && w.id === ph.ws ? ' active' : '') + '" data-act="fs-pick" data-kind="ws" data-id="' + esc(w.id) + '"><div class="pd-row-avatar">' + avatarHtml('host') + '</div>' +
        '<div class="pd-row-main"><div class="pd-row-line"><span class="pd-row-title">' + esc(w.name) + '</span></div><div class="pd-row-sub">' + esc(w.rootPath) + '</div></div></button>';
    }).join('') : pdH('<div class="pd-empty">还没有工作区</div>');
    out += pdH('<div class="pd-list-sec">手机</div>');
    if (!ph.phones) { return out + pdH('<div class="pd-empty">正在读取…</div>'); }
    out += ph.phones.length ? ph.phones.map(function (p) {
      return '<button class="pd-row' + (!isWsSrc() && p.id === ph.dev ? ' active' : '') + '" data-act="fs-pick" data-kind="phone" data-id="' + esc(p.id) + '" data-phone="' + esc(p.id) + '" data-name="' + esc(p.name) + '"><div class="pd-row-avatar">' + avatarHtml('phone') + '</div>' +
        '<div class="pd-row-main"><div class="pd-row-line"><span class="pd-row-title">' + esc(p.name) + '</span></div><div class="pd-row-sub">' + (p.online ? pdT('在线') : pdT('不在线')) + '</div></div></button>';
    }).join('') : pdH('<div class="pd-empty">没有在线的手机<br>在手机上打开 PocketDesk 后会出现在这里</div>');
    return out;
  }

  /** canEditFs：当前位置是否允许重命名、删除 */
  function canEditFs() { return fsReady() && !ph.readOnly; }

  function fsMain() {
    var ready = fsReady();
    var canEdit = ready && !ph.readOnly;
    var head = '<header class="pd-head"><div class="pd-head-main"><div class="pd-head-title">' + esc(fsName()) + '</div><div class="pd-head-sub pd-mono">' + esc(ph.root || (isWsSrc() ? '' : pdT('管理手机上的工作空间'))) + '</div></div><div class="pd-head-acts">' +
      (ready ? '<button class="pd-btn" data-act="fs-root">' + icon('folder-search', 16) + pdH('更换目录</button>') : '') +
      (canEdit ? '<button class="pd-btn" data-act="fs-mkdir">' + icon('folder-plus', 16) + pdH('新建文件夹</button>') +
        '<button class="pd-btn pd-btn-primary" data-act="fs-upload">' + icon('upload', 16) + pdH('上传</button>') : '') +
      pdH('<button class="pd-icon-btn" data-act="fs-refresh" title="刷新" aria-label="刷新">') + icon('refresh-cw', 16) + '</button>' +
      (!isWsSrc() && ph.dev ? pdH('<button class="pd-icon-btn" data-act="phone-kick" title="移除这台手机" aria-label="移除这台手机">') + icon('trash', 16) + '</button>' : '') + '</div></header>';
    var body;
    if (!ph.kind && ph.phones) { body = pdH('<div class="pd-empty">没有可管理的位置，先在「设置 → 权限」里添加工作区，或在手机上打开 PocketDesk</div>'); }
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
        return '<tr class="pd-fsrow" data-path="' + esc(p) + '" data-name="' + esc(e.name) + '" data-dir="' + (e.isDir ? 1 : 0) + '"><td><button class="pd-name pd-name-btn" data-act="fs-open" data-path="' + esc(p) + '" data-dir="' + (e.isDir ? 1 : 0) + '">' + tile + '<span>' + esc(e.name) + '</span></button>' + (e.isDir && isWsSrc() ? '<button class="pd-icon-btn" data-act="doc-file-pin" data-dir="1" data-ws="' + esc(ph.ws) + '" data-path="' + esc(p) + '" title="' + esc(pinnedFile(ph.ws, p) ? pdT('取消置顶') : pdT('置顶文件')) + '" aria-label="' + esc(pinnedFile(ph.ws, p) ? pdT('取消置顶') : pdT('置顶文件')) + '">' + icon(pinnedFile(ph.ws, p) ? 'pin-off' : 'pin', 16) + '</button>' : '') + '</td>' +
          '<td class="pd-muted pd-nowrap pd-hide-s">' + (e.isDir ? '' : fmtSize(e.size)) + '</td><td class="pd-muted pd-nowrap pd-hide-s">' + (e.modTime ? fmtTime(e.modTime).slice(0, 16) : '') + '</td>' +
          '</tr>';
      }).join('');
      body = '<div class="pd-crumbs">' + crumbs + (ph.loading ? pdH('<em class="pd-muted" style="margin-left:8px;font-style:normal">加载中…</em>') : '') + '</div>' +
        '<div class="pd-card' + (canEdit ? ' pd-drop' : '') + '">' + (rows ? pdH('<table class="pd-table"><tr><th>名称</th><th class="pd-hide-s" style="width:90px">大小</th><th class="pd-hide-s" style="width:140px">修改时间</th></tr>') + rows + '</table>' :
          '<div class="pd-empty">' + (canEdit ? pdT('这个文件夹是空的，把文件拖进来即可上传') : pdT('这个文件夹是空的')) + '</div>') + '</div>';
    }
    return head + '<div class="pd-page"><div class="pd-page-inner" style="max-width:none">' + body + '</div></div><input type="file" id="fs-file" class="pd-file-input" multiple tabindex="-1" aria-hidden="true">';
  }

  function phoneCall(op, args) { return api('POST', '/admin/api/phone/' + encodeURIComponent(ph.dev) + '/call', { op: op, args: args || {} }); }
  function phoneFileUrl(p) { return '/admin/api/phone/' + encodeURIComponent(ph.dev) + '/file?path=' + encodeURIComponent(p); }
  function fsUrl(p) { return isWsSrc() ? wsBase() + '/file?path=' + encodeURIComponent(p) : phoneFileUrl(p); }
  function fsParent(p) { var i = p.lastIndexOf('/'); return i < 0 ? '' : p.slice(0, i); }
  function fsRedraw() { if (route().page === 'phone') { renderList(); renderMain(); } }

  /**
   * fsLoad：刷新左侧列表并读取当前目录
   *
   * 处理流程：
   * 1、读取在线的手机；当前位置失效（工作区被删、手机下线）或还没选时，改选第一个电脑工作区，没有则选第一台手机
   * 2、读取当前目录
   */
  function fsLoad() {
    ph.loading = true;
    fsRedraw();
    return (host ? Promise.resolve() : loadHost()).then(function () {
      return api('GET', '/admin/api/phones');
    }).then(function (list) {
      // 1、位置
      ph.phones = (list || []).filter(function (p) { return p.online; });
      var wss = (host && host.workspaces) || [];
      var ok = ph.kind === 'ws' ? wss.some(function (w) { return w.id === ph.ws; }) : ph.kind === 'phone' && ph.phones.some(function (p) { return p.id === ph.dev; });
      if (!ok) {
        ph.path = '';
        ph.entries = [];
        if (wss.length) { ph.kind = 'ws'; ph.ws = wss[0].id; ph.dev = ''; }
        else if (ph.phones.length) { ph.kind = 'phone'; ph.dev = ph.phones[0].id; ph.ws = ''; }
        else { ph.kind = ''; ph.ws = ''; ph.dev = ''; ph.root = ''; ph.error = ''; return; }
      }
      // 2、目录
      if (isWsSrc()) {
        return api('GET', wsBase() + '/list?path=' + encodeURIComponent(ph.path || '.')).then(function (r) {
          ph.entries = r.entries || [];
          ph.readOnly = !!r.readOnly;
          ph.root = wsById(ph.ws).rootPath;
          ph.error = '';
        });
      }
      return phoneCall('list', { path: ph.path }).then(function (r) {
        ph.entries = r.entries || [];
        ph.readOnly = false;
        ph.root = r.root || '';
        ph.error = '';
      });
    }).catch(function (er) { ph.error = er.message; }).then(function () { ph.loading = false; fsRedraw(); });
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
        return fetch(url, { method: 'PUT', body: f, credentials: 'same-origin' }).then(function (res) {
          if (res.ok) { return; }
          return res.json().catch(function () { return null; }).then(function (d) { throw new Error(PdI18n.error(d && d.message) || pdT('上传失败')); });
        });
      });
    }, Promise.resolve()).then(function () { toast(pdT('已上传')); fsLoad(); }).catch(function (er) { toast(er.message); fsLoad(); });
  }

  function phoneUpload(files) {
    if (!files.length || !ph.dev) { return; }
    toast(pdT('正在上传 ') + files.length + pdT(' 个文件到手机…'));
    uploadForm('/admin/api/phone/' + encodeURIComponent(ph.dev) + '/upload?dir=' + encodeURIComponent(ph.path), files)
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
      imagePreview(name, fsUrl(p), isWsSrc() ? workspaceFileActions(ph.ws, p) + '<button class="pd-btn" data-act="fs-reveal" data-path="' + esc(p) + '">' + icon('folder-open', 16) + pdH('显示</button>')
        : '<button class="pd-btn" data-act="phone-fetch" data-path="' + esc(p) + '">' + icon('download', 16) + pdH('存到电脑</button>'));
      return;
    }
    if (isWsSrc() && (TEXT_EXT.test(name) || /\.(pdf|docx|xlsx|pptx|epub)$/i.test(name))) {
      location.hash = documentURL(ph.ws, p);
      return;
    }
    if (!TEXT_EXT.test(name)) {
      if (isWsSrc()) {
        api('POST', '/admin/api/open', { which: 'wsfile', id: ph.ws, path: p }).catch(function (er) { toast(er.message); });
        return;
      }
      toast(pdT('正在从手机取文件…'));
      api('POST', '/admin/api/phone/' + encodeURIComponent(ph.dev) + '/fetch', { path: p, open: true }).catch(function (er) { toast(er.message); });
      return;
    }
    editTextFile(p);
  }

  function editTextFile(p, workspaceID) {
    var name = documentName(p);
    var raw = workspaceID ? documentBase(workspaceID) + '/file' + documentQuery(p) : fsUrl(p);
    var readOnly = workspaceID ? ((wsById(workspaceID) || {}).readOnly || (host && !host.config.features.fileEdit)) : ph.readOnly;
    fetch(raw, { credentials: 'same-origin' }).then(function (res) {
      if (!res.ok) { return res.json().then(function (d) { throw new Error(PdI18n.error(d && d.message) || pdT('读取失败')); }); }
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
      fetch((workspaceID ? documentBase(workspaceID) : wsBase()) + '/file?path=' + encodeURIComponent(p), { method: 'PUT', headers: { 'If-Match': ph.etag || '*' }, body: text, credentials: 'same-origin' }).then(function (res) {
        if (res.ok) { done(); return; }
        return res.json().catch(function () { return null; }).then(function (d) { throw new Error(PdI18n.error(d && d.message) || pdT('保存失败')); });
      }).catch(function (er) { toast(er.message); });
      return;
    }
    var f = new File([text], p.split('/').pop(), { type: 'text/plain' });
    uploadForm('/admin/api/phone/' + encodeURIComponent(ph.dev) + '/upload?overwrite=1&dir=' + encodeURIComponent(fsParent(p)), [f]).then(done).catch(function (er) { toast(er.message); });
  }

  /** phoneRootPicker：浏览手机存储选择工作空间目录 */
  function phoneRootPicker(p) {
    phoneCall('browse', { path: p || '' }).then(function (r) {
      var dirs = (r.dirs || []).map(function (d) {
        return '<button class="pd-pick-row" data-act="phone-browse" data-path="' + esc(r.path + '/' + d) + '">' + icon('folder', 16) + '<span>' + esc(d) + '</span></button>';
      }).join('') || pdH('<div class="pd-empty">没有子文件夹</div>');
      modal(pdT('选择手机工作空间'),
        '<div class="pd-mono pd-muted" style="font-size:12px;word-break:break-all">' + esc(r.path) + '</div>' +
        (r.parent ? '<button class="pd-pick-row" data-act="phone-browse" data-path="' + esc(r.parent) + '">' + icon('chevron-left', 16) + pdH('<span>上一级</span></button>') : '') +
        '<div class="pd-pick-list">' + dirs + '</div>',
        pdH('<button class="pd-btn" data-act="modal-close">取消</button><button class="pd-btn pd-btn-primary" data-act="phone-setroot" data-path="') + esc(r.path) + pdH('">使用这个文件夹</button>'));
    }).catch(function (er) { toast(er.message); });
  }

  /* ---------- 设置 ---------- */

  function settingsMain(section) {
    var name = (SETTINGS.filter(function (s) { return s[0] === section; })[0] || SETTINGS[0])[1];
    var body = host ? ({ overview: overviewView, workspaces: workspacesView, devices: devicesView, transfer: transferView, security: securityView, appearance: appearanceView, documentAI: documentAIView, about: aboutView }[section] || overviewView)() : ['', ''];
    return '<header class="pd-head"><div class="pd-head-main"><div class="pd-head-title">' + name + '</div></div>' + (body[1] ? '<div class="pd-head-acts">' + body[1] + '</div>' : '') + '</header>' +
      '<div class="pd-page"><div class="pd-page-inner">' + (host ? body[0] : pdH('<div class="pd-empty">正在读取…</div>')) + '</div></div>';
  }

  var documentImport = null;
  var documentFormats = [['chat_completions', 'Chat Completions'], ['responses', 'Responses'], ['messages', 'Anthropic Messages']];

  function documentAIView() {
    var ai = host.config.documentAI || {};
    documentImport = null;
    return [pdH('<div class="pd-card pd-document-ai"><button class="pd-btn" data-act="document-ai-import">') +
      icon('server', 16) + esc(pdT('从 CC Switch 选择')) + '</button><p id="doc-ai-provider" class="pd-muted" hidden></p>' +
      pdH('<div class="pd-field"><label for="doc-ai-format">接口格式</label><select class="pd-input" id="doc-ai-format">') +
      documentFormats.map(function (f) {
        return '<option value="' + f[0] + '"' + ((ai.format || 'chat_completions') === f[0] ? ' selected' : '') + '>' + f[1] + '</option>';
      }).join('') + '</select></div>' +
      pdH('<div class="pd-field"><label for="doc-ai-endpoint">模型接口地址</label>') +
      '<input class="pd-input" type="url" id="doc-ai-endpoint" placeholder="https://…/v1/…" value="' + esc(ai.endpoint || '') + '"></div>' +
      pdH('<div class="pd-field"><label for="doc-ai-model">模型名称</label><input class="pd-input" id="doc-ai-model" value="') + esc(ai.model || '') + '"></div>' +
      pdH('<div class="pd-field"><label for="doc-ai-key">API 密钥</label><input autocomplete="new-password" class="pd-input" type="password" id="doc-ai-key" placeholder="留空保留现有密钥"></div>') +
      '<p class="pd-muted">' + esc(pdT('设置在手机和电脑间共用。提问时，文档文字会发送给选定的模型服务。')) + '</p>' +
      pdH('<button class="pd-btn pd-btn-primary" data-act="document-ai-save">保存</button></div>'), ''];
  }

  function chooseDocumentProvider() {
    return Promise.all(['claude', 'codex'].map(function (kind) {
      return api('GET', P + '/api/agents/' + kind + '/providers').then(function (result) {
        return (result.list || []).map(function (p) { return { kind: kind, provider: p }; });
      });
    })).then(function (groups) {
      var list = groups.flat();
      if (!list.length) { toast(pdT('没有可选的 CC Switch 供应商，可手动填写')); return; }
      if (route().section !== 'documentAI') { return; }
      modal(pdT('从 CC Switch 选择'), list.map(function (item, i) {
        var p = item.provider;
        return '<button class="pd-row pd-doc-provider-choice" data-act="document-ai-pick" data-index="' + i +
          '">' + icon('server', 18) + '<span class="pd-row-main"><span class="pd-row-line">' + esc(p.name) +
          '</span><span class="pd-row-sub">' + esc((item.kind === 'claude' ? 'Claude Code' : 'Codex') + (p.host ? ' · ' + p.host : '')) + '</span></span></button>';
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
          label.textContent = p.name;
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
    var body = {
      endpoint: document.getElementById('doc-ai-endpoint').value,
      model: document.getElementById('doc-ai-model').value,
      format: document.getElementById('doc-ai-format').value,
      key: document.getElementById('doc-ai-key').value
    };
    if (!body.endpoint.trim() || !body.model.trim()) { toast(pdT('请填写模型接口地址和模型名称')); return; }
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
  function toggle(id, on) { return '<label class="pd-switch"><input type="checkbox" id="' + id + '"' + (on ? ' checked' : '') + '><span></span></label>'; }
  function fmtFp(fp) { return ((fp || '').toUpperCase().match(/.{1,4}/g) || []).join(' '); }
  function platformName(p) { return { ios: 'iOS', android: 'Android', web: pdT('浏览器') }[p] || p || pdT('未知'); }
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
    var online = host.devices.filter(function (d) { return d.online; }).length;
    var paired = host.devices.filter(function (d) { return !d.revoked; }).length;
    var addrs = (host.addresses || []).map(function (a) {
      return '<div><span class="pd-mono">' + esc(a.ip) + '</span> <span class="pd-tag' + (a.kind === 'tailscale' ? '' : ' pd-tag-ok') + '">' + (a.kind === 'tailscale' ? 'Tailscale' : pdT('局域网')) + '</span></div>';
    }).join('') || pdH('<span class="pd-muted">未检测到局域网或 Tailscale 地址</span>');
    var agents = (host.agents || []).map(function (a) {
      var n = sessions.filter(function (s) { return s.kind === a.kind; }).length;
      return '<button class="pd-agent' + (a.installed ? '' : ' off') + '" data-act="agent" data-kind="' + esc(a.kind) + '"' + (a.installed ? '' : ' disabled') + '>' + avatarHtml(a.kind) +
        '<div style="min-width:0;flex:1"><div>' + esc(a.label) + '</div><div class="pd-muted" style="font-size:12px">' + (a.installed ? esc(a.version || pdT('已安装')) + (n ? ' · ' + n + pdT(' 个会话') : '') : pdT('未安装')) + '</div></div>' +
        (a.installed ? '<span class="pd-muted">' + icon('chevron-right', 16) + '</span>' : '') + '</button>';
    }).join('');
    return ['<div class="pd-hero"><div class="pd-hero-icon">' + icon('monitor', 26) + '</div><div><div class="pd-hero-name">' + esc(host.host.name) + pdH('</div><div class="pd-hero-state"><i></i>运行中 · 端口 ') + host.host.port + '</div></div>' +
      '<div class="pd-stats"><div><b>' + online + pdH('</b><span>在线手机</span></div><div><b>') + paired + pdH('</b><span>已配对</span></div><div><b>') + host.workspaces.length + pdH('</b><span>工作区</span></div></div></div>') +
      pdH('<div class="pd-h2">连接</div><div class="pd-card"><dl class="pd-kv"><dt>访问地址</dt><dd>') + addrs + pdH('</dd><dt>证书指纹</dt><dd class="pd-mono" style="font-size:12px">') + esc(fmtFp(host.host.fingerprint)) + '</dd></dl></div>' +
      remoteCard() +
      pdH('<div class="pd-h2">AI 编程工具</div><div class="pd-agents">') + agents + '</div>',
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
    return pdH('<div class="pd-h2">异地连接</div><div class="pd-card"><div class="pd-setting">') + tileHtml('wifi', 'var(--pd-tile-blue)') +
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
    return ['<div class="pd-card">' + (rows ? pdH('<table class="pd-table"><tr><th>名称</th><th>路径</th><th style="width:70px">权限</th><th style="width:100px">操作</th></tr>') + rows + '</table>' : pdH('<div class="pd-empty">还没有工作区</div>')) + '</div>' + warns,
      '<button class="pd-btn pd-btn-primary" data-act="ws-add">' + icon('plus', 16) + pdH('添加工作区</button>')];
  }

  function devicesView() {
    var rows = host.devices.map(function (d) {
      var status = d.revoked ? pdH('<span class="pd-tag">已吊销</span>') : d.online ? pdH('<span class="pd-tag pd-tag-ok">在线</span>') : '<span class="pd-muted">' + ago(d.lastSeen) + '</span>';
      var act = d.online && !d.revoked ? '<button class="pd-link pd-link-danger" data-act="dev-revoke" data-id="' + esc(d.id) + '" data-name="' + esc(d.name) + pdH('">吊销</button>')
        : '<button class="pd-link pd-link-danger" data-act="dev-remove" data-id="' + esc(d.id) + '" data-name="' + esc(d.name) + pdH('">移除</button>');
      return '<tr><td><div class="pd-name">' + tileHtml('smartphone', d.revoked ? 'var(--pd-tile-ink)' : 'var(--pd-tile-teal)') + esc(d.name) + '</div></td><td class="pd-muted pd-hide-s">' + esc(platformName(d.platform)) + '</td><td>' + status + '</td><td>' + act + '</td></tr>';
    }).join('');
    return ['<div class="pd-card">' + (rows ? pdH('<table class="pd-table"><tr><th>名称</th><th class="pd-hide-s">系统</th><th>状态</th><th style="width:70px">操作</th></tr>') + rows + '</table>' : pdH('<div class="pd-empty">还没有配对的手机</div>')) + '</div>' +
      pdH('<div class="pd-muted" style="font-size:12px;margin:10px 2px">移除或吊销后，这台手机需要重新扫码配对才能再连接。</div>'),
      (host.devices.some(function (d) { return !d.online || d.revoked; }) ? '<button class="pd-btn" data-act="dev-remove-offline">' + icon('trash', 16) + pdH('移除全部不在线设备</button>') : '') +
      '<button class="pd-btn pd-btn-primary" data-act="pair">' + icon('qr-code', 16) + pdH('配对新手机</button>')];
  }

  function transferView() {
    var c = host.config, n = c.notify || {};
    return [pdH('<div class="pd-h2">收件目录</div><div class="pd-card"><div class="pd-form-grid" style="grid-template-columns:1fr">') +
      pdH('<div class="pd-form-row"><div class="pd-field"><label for="inbox">两端互传的文件存到这里的日期文件夹</label><input class="pd-input pd-mono" id="inbox" value="') + esc(c.transfer.inboxDir) + '"></div>' +
      pdH('<button class="pd-btn" data-act="pick-folder" data-target="inbox" data-prompt="选择收件目录">') + icon('folder-search', 16) + pdH('选择…</button>') +
      pdH('<button class="pd-btn" data-act="open-inbox" title="在访达中打开" aria-label="打开收件目录">') + icon('folder-open', 16) + '</button></div></div>' +
      '<div class="pd-setting">' + tileHtml('pause', 'var(--pd-tile-amber)') + pdH('<div class="pd-setting-text"><div>暂停所有传输</div><div class="pd-setting-desc">暂停期间手机会自动等待，恢复后继续</div></div>') + toggle('pause-all', host.transfersPaused) + '</div></div>' +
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
    return ['<div class="pd-card">' +
      setting('bot', 'var(--pd-tile-indigo)', pdT('Agent 会话'), pdT('向电脑上的 AI 编程工具发送提示词'), 'f-agents', f.agents) +
      setting('terminal', 'var(--pd-tile-ink)', pdT('终端'), pdT('手机可在电脑上执行任意命令，每次进入需验证指纹或面容'), 'f-terminal', f.terminal) +
      setting('pencil', 'var(--pd-tile-amber)', pdT('文件编辑'), pdT('可保存、重命名、移动和删除工作区文件'), 'f-fileEdit', f.fileEdit) +
      '<div class="pd-setting">' + tileHtml('clock', 'var(--pd-tile-blue)') + pdH('<div class="pd-setting-text"><div>终端空闲自动结束</div><div class="pd-setting-desc">没有输入也没有连接超过设定小时数后结束</div></div>') +
      '<input class="pd-input" id="idle" type="number" min="1" max="720" style="width:80px" value="' + host.config.terminalIdleHours + pdH('" aria-label="小时"></div></div>') +
      pdH('<div class="pd-h2">操作记录</div><div class="pd-card" id="audit"><div class="pd-empty">正在加载…</div></div>'), ''];
  }

  function appearanceView() {
    var view = PDX.appearanceHtml();
    var font = load('pd.markdownFont', 'sans');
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
    return [pdH('<div class="pd-card"><dl class="pd-kv"><dt>版本</dt><dd>') + esc(host.host.version) + pdH('</dd><dt>数据目录</dt><dd class="pd-mono" style="font-size:12px">') + esc(host.dataDir) + '</dd></dl></div>' +
      '<div class="pd-savebar" style="justify-content:flex-start"><button class="pd-btn pd-btn-danger" data-act="quit">' + icon('log-out', 16) + pdH('退出服务</button></div>'), ''];
  }

  function loadAudit() {
    api('GET', '/admin/api/audit').then(function (list) {
      var el = document.getElementById('audit');
      if (!el) { return; }
      var names = { desktop: pdT('电脑') };
      host.devices.forEach(function (d) { names[d.id] = d.name; });
      if (!list.length) { el.innerHTML = pdH('<div class="pd-empty">暂无记录</div>'); return; }
      el.innerHTML = pdH('<table class="pd-table" style="font-size:12px"><tr><th>时间</th><th>设备</th><th>操作</th><th class="pd-hide-s">详情</th></tr>') + list.slice(0, 100).map(function (a) {
        var detail = JSON.stringify(a.detail) || '';
        if (detail.length > 160) { detail = detail.slice(0, 160) + '…'; }
        return '<tr><td class="pd-nowrap">' + fmtTime(a.createdAt) + '</td><td class="pd-nowrap">' + esc(names[a.deviceId] || pdT('电脑')) + '</td><td class="pd-nowrap">' + esc(a.action) + '</td><td class="pd-hide-s pd-path">' + esc(detail) + '</td></tr>';
      }).join('') + '</table>';
    }).catch(function () {});
  }

  /* ---------- 配对 ---------- */
  function pairBody() {
    if (!pairInfo) { return pdH('<div class="pd-pair-body"><div class="pd-pair-title">配对新手机</div><div class="pd-muted">正在生成配对码…</div></div>'); }
    var addr = (pairInfo.addresses || [])[0] || pdT('未检测到局域网地址');
    return pdH('<div class="pd-pair-body"><div class="pd-pair-title">配对新手机</div>') +
      pdH('<div class="pd-qr"><img alt="配对二维码" src="') + esc(pairInfo.qr) + '"></div><div class="pd-muted" id="pair-left">' + countdownText() + '</div>' +
      pdH('<div class="pd-steps"><div class="pd-step"><div class="pd-stepnum">1</div><div>在手机上打开 PocketDesk，点消息页右上角「+ → 扫一扫」</div></div>') +
      pdH('<div class="pd-step"><div class="pd-stepnum">2</div><div>对准上方二维码扫描，或手动输入下方配对码</div></div>') +
      pdH('<div class="pd-step"><div class="pd-stepnum">3</div><div>在电脑上点击「允许」完成配对</div></div></div>') +
      pdH('<div class="pd-codebox"><div><div class="pd-muted" style="font-size:11px">手动配对码</div><div class="pd-code-big">') + esc(pairInfo.code) + '</div></div>' +
      '<div class="pd-muted" style="font-size:11px;text-align:right">' + esc(pairInfo.hostName) + '<br><span class="pd-mono">' + esc(addr) + '</span></div></div>' +
      pdH('<div style="display:flex;gap:8px"><button class="pd-btn" data-act="pair-refresh">换一个配对码</button><button class="pd-btn" data-act="pair-close">关闭</button></div></div>');
  }
  function countdownText() {
    if (!pairInfo) { return ''; }
    var left = Math.max(0, Math.floor((pairInfo.expiresAt - Date.now()) / 1000));
    if (left === 0) { return pdT('配对码已过期，请点「换一个配对码」'); }
    return pdH('配对码 5 分钟内有效，剩余 <span class="pd-countdown">') + pad(Math.floor(left / 60)) + ':' + pad(left % 60) + '</span>';
  }
  /** startPair：生成配对码；主窗口里以弹窗显示，独立配对窗口占满 */
  function startPair() {
    pairInfo = null;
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
    if (route().page === 'pair') { location.hash = 'settings/devices'; } else { closeModal(); }
  }

  /* ---------- 弹窗 ---------- */
  function modal(t, body, foot) {
    modalRoot.innerHTML = '<div class="pd-scrim"><div class="pd-dialog" role="dialog" aria-modal="true" aria-label="' + esc(t) + '">' +
      '<div class="pd-dialog-head"><div class="pd-dialog-title">' + esc(t) + pdH('</div><button class="pd-icon-btn" data-act="modal-close" aria-label="关闭">') + icon('x', 18) + '</button></div>' +
      '<div class="pd-modal-body">' + body + '</div><div class="pd-dialog-foot">' + foot + '</div></div></div>';
    var first = modalRoot.querySelector('input,button.pd-btn-primary');
    if (first) { first.focus(); }
  }
  function closeModal() { modalRoot.innerHTML = ''; }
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
  function loadHost() {
    return api('GET', '/admin/api/state').then(function (s) {
      var first = !host;
      host = s;
      checkRequests();
      var r = route();
      // 首次读到状态时绘制设置页；之后只刷新纯展示的分区，避免冲掉正在编辑的输入
      if (r.page === 'settings' && !modalRoot.innerHTML && (first || r.section === 'overview' || r.section === 'devices')) { renderMain(); }
      if (r.page === 'chat') { renderHead(); }
      // 文件页左侧的工作区列表有变化时刷新
      var sig = JSON.stringify((s.workspaces || []).map(function (w) { return [w.id, w.name, w.rootPath]; }));
      if (r.page === 'phone' && sig !== wsSig) { wsSig = sig; renderList(); } else { wsSig = sig; }
      if (!document.getElementById('rail') && r.page !== 'pair') { render(); }
    }).catch(function () {});
  }

  /** checkRequests：有手机请求配对时弹窗确认 */
  function checkRequests() {
    (host.pending || []).forEach(function (req) {
      if (shownRequests[req.id]) { return; }
      shownRequests[req.id] = true;
      modal(pdT('配对请求'), '<div style="display:flex;gap:12px;align-items:center">' + avatarHtml('phone') +
        pdH('<div>是否允许「') + esc(req.name) + pdH('」配对？<div class="pd-muted" style="font-size:12px">允许后这台手机可以访问已授权的工作区并控制 AI 编程工具</div></div></div>'),
        '<button class="pd-btn" data-act="req" data-id="' + esc(req.id) + pdH('" data-allow="0">拒绝</button><button class="pd-btn pd-btn-primary" data-act="req" data-id="') + esc(req.id) + pdH('" data-allow="1">允许</button>'));
    });
  }

  /* ---------- 事件 ---------- */
  document.addEventListener('click', function (e) {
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
    var t = e.target.closest('[data-go],[data-act]');
    if (!t) { return; }
    if (t.dataset.go) {
      if (t.dataset.go.indexOf('doc/') === 0) { closeModal(); }
      location.hash = t.dataset.go;
      return;
    }
    var act = t.dataset.act, id = t.dataset.id, sid = route().sid;
    if (documentAction(act, t)) { return; }
    switch (act) {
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
      case 'document-ai-import': chooseDocumentProvider(); break;
      case 'document-ai-save': saveDocumentAI(t); break;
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
        confirmBox(pdT('删除 ') + ids.length + pdT(' 个聊天'), pdT('只删除电脑上的这些聊天，手机上的会话保留。'), pdT('删除'), function () {
          ids.forEach(hideSession);
          selMode = false;
          selected = {};
          if (ids.indexOf(route().sid) >= 0) { location.hash = 'chat'; }
          renderList();
          renderRail();
          toast(pdT('已删除'));
        });
        break;
      case 'pair': startPair(); break;
      case 'pair-refresh': startPair(); break;
      case 'pair-close':
        if (t.classList.contains('pd-scrim') && e.target !== t) { return; }
        closePair();
        break;
      case 'req':
        api('POST', '/admin/api/pair/' + encodeURIComponent(id), { allow: t.dataset.allow === '1' }).then(function () {
          closeModal();
          toast(t.dataset.allow === '1' ? pdT('已允许配对') : pdT('已拒绝'));
          if (t.dataset.allow === '1' && pairInfo) { clearInterval(pairTimer); pairInfo = null; }
          setTimeout(loadHost, 600);
        }).catch(function (er) { closeModal(); toast(er.message); });
        break;
      // 聊天
      case 'send': send(); break;
      case 'attach': document.getElementById('file-any').click(); break;
      case 'attach-image': document.getElementById('file-img').click(); break;
      case 'unpend': pending.splice(+t.dataset.i, 1); renderPending(); break;
      case 'interrupt':
        api('POST', P + '/api/sessions/' + encodeURIComponent(sid) + '/interrupt').then(function () { toast(pdT('已打断')); }).catch(function (er) { toast(er.message); });
        break;
      case 'retry':
        api('POST', P + '/api/sessions/' + encodeURIComponent(sid) + '/retry').catch(function (er) { toast(er.message); });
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
      case 'preview':
        imagePreview(t.dataset.name, '/admin/api/assistant/file?seq=' + t.dataset.seq,
          '<button class="pd-btn" data-act="file-open" data-seq="' + t.dataset.seq + '">' + icon('external-link', 16) + pdH('打开</button>') +
          '<button class="pd-btn" data-act="file-reveal" data-seq="' + t.dataset.seq + '">' + icon('folder-open', 16) + pdH('显示</button>'), t.dataset.seq);
        break;
      case 'diff-open':
        if (isImage(t.dataset.abs)) {
          imagePreview(t.dataset.abs.split(/[\\/]/).pop(), '/admin/api/local-file?path=' + encodeURIComponent(t.dataset.abs),
            '<button class="pd-btn" data-act="diff-open-app" data-abs="' + esc(t.dataset.abs) + '">' + icon('external-link', 16) + pdH('打开</button>') +
            '<button class="pd-btn" data-act="diff-reveal" data-abs="' + esc(t.dataset.abs) + '">' + icon('folder-open', 16) + pdH('显示</button>'));
          break;
        }
      case 'diff-open-app':
        api('POST', '/admin/api/open', { which: 'abs', path: t.dataset.abs }).catch(function (er) { toast(er.message); });
        break;
      case 'diff-reveal':
        api('POST', '/admin/api/open', { which: 'abs', path: t.dataset.gone === '1' ? t.dataset.abs.replace(/[\\/][^\\/]*$/, '') : t.dataset.abs, reveal: t.dataset.gone !== '1' }).catch(function (er) { toast(er.message); });
        break;
      case 'file-open':
      case 'file-reveal':
        api('POST', '/admin/api/assistant/open', { seq: +t.dataset.seq, reveal: act === 'file-reveal' }).catch(function (er) { toast(er.message); });
        break;
      case 'cmd': pickCmd(t.dataset.cmd); break;
      case 'head-model':
        var rm = t.getBoundingClientRect(), sm = session(sid);
        var mopts = [['model', pdT('切换模型'), false, 'cpu']];
        if (sm && (sm.kind === 'claude' || sm.kind === 'codex')) { mopts.push(['provider', pdT('模型供应商'), false, 'server']); }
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
      case 'external-pick': importExternal(externalList[+t.dataset.i]); break;
      case 'diff-ref': diffModal(sid, t.dataset.ref, t.dataset.path); break;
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
        if (kind === 'claude' || kind === 'codex') { opts.push(['auto', AGENT[kind] + pdT(' 免审批'), false, 'shield-alert']); }
        popMenu(ra.left, ra.bottom + 4, opts).then(function (k) {
          if (!k) { return; }
          if (k.indexOf('open:') === 0) { unhideSession(k.slice(5)); location.hash = 'chat/' + encodeURIComponent(k.slice(5)); return; }
          newSession(kind, k === 'auto');
        });
        break;
      case 'remote-download':
        api('POST', '/admin/api/remote/download').then(function () { toast(pdT('已在浏览器打开 Tailscale 官方下载页')); }).catch(function (er) { toast(er.message); });
        break;
      case 'clash-script':
        api('GET', '/admin/api/remote/clash-script').then(function (r) {
          modal(pdT('Clash 分流脚本'), pdH('<div class="pd-muted" style="font-size:12px;margin-bottom:8px">1、只改脚本开头的「填写区」，填上住宅代理<br>2、Clash Verge：订阅页 →「全局扩展脚本」→ 整份粘贴 → 保存<br>3、订阅自己的「扩展脚本」保持为空，否则会覆盖这里的设置</div>') +
            '<textarea id="clash-text" class="pd-input pd-mono" readonly style="width:100%;height:280px;font-size:12px">' + esc(r.script) + '</textarea>',
            pdH('<button class="pd-btn" data-act="modal-close">关闭</button><button class="pd-btn pd-btn-primary" data-act="clash-copy">复制</button>'));
        }).catch(function (er) { toast(er.message); });
        break;
      case 'clash-copy':
        var ta = document.getElementById('clash-text');
        if (ta) { copyText(ta.value); }
        break;
      case 'remote-check':
        loadHost().then(function () { renderMain(); toast(host.remote && host.remote.state === 'ready' ? pdT('已连通') : pdT('还没有检测到 Tailscale 地址')); });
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
        ph.kind = t.dataset.kind; ph.ws = t.dataset.kind === 'ws' ? id : ''; ph.dev = t.dataset.kind === 'phone' ? id : ''; ph.path = ''; ph.entries = []; ph.error = '';
        fsLoad();
        break;
      case 'pin-dir-open':
        ph.kind = 'ws'; ph.ws = t.dataset.ws; ph.dev = ''; ph.path = t.dataset.path; ph.entries = []; ph.error = '';
        location.hash = 'phone'; fsLoad();
        break;
      case 'fs-refresh': fsLoad(); break;
      case 'phone-kick':
        var cur = (ph.phones || []).filter(function (p) { return p.id === ph.dev; })[0];
        if (cur) { kickPhone(cur.id, cur.name); }
        break;
      case 'fs-cd': ph.path = t.dataset.path; fsLoad(); break;
      case 'fs-open':
        if (t.dataset.dir === '1') { ph.path = t.dataset.path; fsLoad(); } else { fsOpen(t.dataset.path); }
        break;
      case 'fs-upload': document.getElementById('fs-file').click(); break;
      case 'fs-reveal':
        api('POST', '/admin/api/open', { which: 'wsfile', id: ph.ws, path: t.dataset.path, reveal: true }).catch(function (er) { toast(er.message); });
        break;
      case 'phone-fetch':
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
        uploadForm('/admin/api/assistant/files', sendQueue).catch(function (e) { toast(e.message); });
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
          api('DELETE', '/admin/api/devices/' + encodeURIComponent(id)).then(function () { toast(pdT('已吊销')); loadHost().then(renderMain); }).catch(function (er) { toast(er.message); });
        });
        break;
      case 'dev-remove':
        confirmBox(pdT('移除设备'), pdT('移除「') + esc(t.dataset.name) + pdT('」后，它需要重新扫码配对才能再连接。'), pdT('移除'), function () {
          api('POST', '/admin/api/devices/' + encodeURIComponent(id) + '/remove').then(function () { toast(pdT('已移除')); loadHost().then(renderMain); }).catch(function (er) { toast(er.message); });
        });
        break;
      case 'dev-remove-offline':
        var off = host.devices.filter(function (d) { return !d.online || d.revoked; });
        confirmBox(pdT('移除全部不在线设备'), pdT('将移除 ') + off.length + pdT(' 台不在线的设备，它们需要重新扫码配对才能再连接。'), pdT('移除'), function () {
          Promise.all(off.map(function (d) { return api('POST', '/admin/api/devices/' + encodeURIComponent(d.id) + '/remove').catch(function () {}); }))
            .then(function () { toast(pdT('已移除')); loadHost().then(renderMain); });
        });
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

  /** deleteSession：只删除电脑端的这条聊天，手机端的会话保留 */
  function deleteSession(id) {
    var s = session(id);
    confirmBox(pdT('删除该聊天'), pdT('只删除电脑上的这条聊天，手机上的会话保留。') + (s && s.kind === 'assistant' ? pdT('之后可在「+」里重新打开文件传输助手。') : ''), pdT('删除'), function () {
      hideSession(id);
      if (route().sid === id) { location.hash = 'chat'; }
      renderList();
      renderRail();
    });
  }

  /** openAssistant：打开文件传输助手；删除过的重新显示 */
  function openAssistant() {
    var a = sessions.filter(function (x) { return x.kind === 'assistant'; })[0];
    if (!a) { toast(pdT('暂时无法打开，请稍后再试')); return; }
    unhideSession(a.id);
    location.hash = 'chat/' + encodeURIComponent(a.id);
    renderList();
    renderRail();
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
    if (k === 'pin' && s) {
      api('PATCH', P + '/api/sessions/' + encodeURIComponent(sid), { pinned: !s.pinned }).then(function (s2) { s.pinned = s2.pinned; renderList(); }).catch(function (er) { toast(er.message); });
    }
  }

  // 右键：消息可复制、删除、复制全部；会话可置顶、标为已读或未读
  document.addEventListener('contextmenu', function (e) {
    var msg = e.target.closest('.pd-msg,.pd-sys');
    var row = e.target.closest('.pd-row[data-sid]');
    var phone = e.target.closest('.pd-row[data-phone]');
    var fsr = e.target.closest('.pd-fsrow');
    var pv = e.target.closest('.pd-viewer img[data-seq]');
    if (pv) {
      e.preventDefault();
      popMenu(e.clientX, e.clientY, [['copy-file', pdT('复制图片'), false, 'copy']]).then(function (k) { if (k) { copyFileMsg(+pv.dataset.seq); } });
      return;
    }
    if (fsr) {
      e.preventDefault();
      var fsItems = [];
      if (isWsSrc()) { fsItems.push(['fs-reveal', pdT('在访达中显示'), false, 'folder-open']); }
      else if (fsr.dataset.dir !== '1') { fsItems.push(['phone-fetch', pdT('存到电脑'), false, 'download']); }
      if (route().page === 'phone' && canEditFs()) { fsItems.push(['fs-rename', pdT('重命名'), false, 'pencil'], ['fs-delete', pdT('删除'), true, 'trash']); }
      if (fsItems.length) {
        popMenu(e.clientX, e.clientY, fsItems).then(function (k) {
          if (!k) { return; }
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
      if (!isFile) { items.push(['fav', pdT('收藏'), false, 'star']); }
      items.push(['copy-all', pdT('复制全部对话'), false, 'copy'], '-', ['delete', pdT('删除'), true, 'trash']);
      popMenu(e.clientX, e.clientY, items).then(function (k) {
        if (k === 'copy-sel') { copyText(sel); }
        if (k === 'copy-file') { copyFileMsg(seq); }
        if (k === 'copy') { copyText(itemText(sid, seq)); }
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
    if (e.key === 'Enter' && (e.ctrlKey || e.metaKey) && documentView && e.target.id === 'doc-input') {
      e.preventDefault(); sendDocumentQuestion(documentView); return;
    }
    var ime = e.isComposing || e.keyCode === 229 || composing || Date.now() - composeEnd < 100;
    if (e.key === 'Escape') { closeMenu(); if (modalRoot.innerHTML) { if (pairInfo && route().page !== 'pair') { closePair(); } else { closeModal(); } } }
    var cmds = document.getElementById('cmds');
    if (e.target.id === 'input' && cmds && !cmds.hidden && !ime) {
      var n = cmds.children.length;
      if (e.key === 'ArrowDown' || e.key === 'ArrowUp') { e.preventDefault(); cmdIndex = (cmdIndex + (e.key === 'ArrowDown' ? 1 : n - 1)) % n; renderCmds(); return; }
      if ((e.key === 'Enter' && !e.shiftKey) || e.key === 'Tab') { e.preventDefault(); pickCmd(cmds.children[cmdIndex].dataset.cmd); return; }
      if (e.key === 'Escape') { cmds.hidden = true; return; }
    }
    if (e.target.id === 'input' && e.key === 'Enter' && !e.shiftKey && !ime) {
      e.preventDefault();
      send();
    }
  });
  document.addEventListener('wheel', function (e) {
    var box = e.target.closest && e.target.closest('.pd-mermaid-box');
    if (!box || !(e.ctrlKey || e.metaKey) || !box.querySelector('.pd-mermaid[data-code]:not(.pd-mermaid-todo)')) { return; }
    e.preventDefault();
    mermaidStep(box, e.deltaY < 0 ? 'in' : 'out');
  }, { passive: false });
  document.addEventListener('input', function (e) {
    if (e.target.id === 'doc-ai-endpoint') { checkDocumentProviderDraft(); }
    if (documentView && e.target.id === 'doc-input') { documentView.draft = e.target.value; }
    if (PDX.onInput(e.target)) { return; }
    if (e.target.id === 'input') { syncSend(); saveDraft(route().sid, e.target.value); cmdIndex = 0; renderCmds(); }
    if (e.target.id === 'search') { query = e.target.value; renderList(); }
  });

  document.addEventListener('change', function (e) {
    var t = e.target;
    if (t.id === 'doc-ai-format') { checkDocumentProviderDraft(); return; }
    if (t.id === 'app-language') { PdI18n.choose(t.value); return; }
    if (t.id === 'markdown-font') { save('pd.markdownFont', t.value); applyMarkdownFont(); return; }
    if (t.id === 'doc-history' && t.value && documentView) {
      var view = documentView, selectedChat = t.value;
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
    if (t.id === 'pause-all') { api('POST', '/admin/api/transfers/pause', { paused: t.checked }).then(loadHost); }
    else if (/^f-/.test(t.id)) {
      var f = Object.assign({}, host.config.features);
      f[t.id.slice(2)] = t.checked;
      api('PATCH', '/admin/api/config', { features: f }).then(function () { toast(pdT('已更新')); loadHost(); }).catch(function (er) { toast(er.message); });
    } else if (t.id === 'idle') {
      var v = parseInt(t.value, 10);
      if (v > 0) { api('PATCH', '/admin/api/config', { terminalIdleHours: v }).then(function () { toast(pdT('已更新')); }); }
    }
  });

  // 粘贴与拖入：聊天中发送（Agent 会话作为附件），手机文件中上传到当前目录
  function dropTarget() {
    var r = route();
    if (modalRoot.innerHTML) { return ''; }
    if (r.page === 'chat' && session(r.sid) && session(r.sid).kind !== 'terminal') { return 'chat'; }
    if (r.page === 'phone' && fsReady() && !ph.readOnly) { return 'files'; }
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
  document.addEventListener('visibilitychange', function () { if (document.visibilityState === 'visible' && route().page === 'chat') { renderMsgs(false); } });

  var lastPage = '';
  window.addEventListener('hashchange', function () {
    var r = route();
    closeMenu();
    if (modalRoot.innerHTML && !modalRoot.querySelector('[data-act="req"]') && !pairInfo) { closeModal(); }
    if (r.page === 'pair') { startPair(); return; }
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
    if (r.page === 'phone') { fsLoad(); }
  });

  /* ---------- 启动 ---------- */
  if (!location.hash) { history.replaceState(null, '', '#chat'); }
  var r0 = route();
  lastPage = r0.page;
  render();
  if (r0.page === 'pair') { startPair(); }
  // 供应商名称用于标题栏显示
  ['claude', 'codex'].forEach(function (k) {
    api('GET', P + '/api/agents/' + k + '/providers').then(function (r) {
      (r.list || []).forEach(function (p) { providerNames[p.id] = p.name; });
      if (route().page === 'chat') { renderHead(); }
    }).catch(function () {});
  });
  loadHost().then(function () {
    refreshPins();
    loadSessions().then(function () {
      if (route().page === 'chat' && !route().sid && !route().file) {
        var first = sessions.filter(function (s) { return s.kind === 'assistant' && !hiddenSess[s.id]; })[0];
        if (first) { location.hash = 'chat/' + encodeURIComponent(first.id); }
      } else if (route().page === 'chat') { renderMain(); }
    });
  });
  if (r0.page === 'phone') { fsLoad(); }
  connect();
  setUnread('', 0);
  // 电脑端状态（在线手机、配对请求）每 3 秒刷新
  setInterval(loadHost, 3000);
})();
