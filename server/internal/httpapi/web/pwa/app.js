/**
 * 手机浏览器应急网页（功能子集）：配对、会话列表、聊天与审批、文件传输助手收发文字和文件。
 */
(function () {
  'use strict';

  var pdT = PdI18n.text, pdH = PdI18n.html;

  document.addEventListener('change', function (event) {
    if (event.target.hasAttribute('data-language')) { PdI18n.choose(event.target.value); }
  });

  var TOKEN_KEY = 'pd.token';
  var AGENT = {
    claude: { short: 'CC', color: '#D97757', label: 'Claude Code' },
    codex: { short: 'CX', color: '#10A37F', label: 'Codex' },
    pi: { short: 'Pi', color: '#6B5BFF', label: 'Pi' },
    dsh: { short: 'DS', color: '#4D6BFE', label: 'DSH' },
    agy: { short: 'AG', color: '#4285F4', label: 'Antigravity' },
    ai: { short: 'AI', color: '#6467F0', label: pdT('AI 对话'), icon: 'sparkles' },
    terminal: { short: '', color: '#333333', label: pdT('终端'), icon: 'terminal' },
    assistant: { short: '', color: '#07C160', label: pdT('文件传输助手'), icon: 'send' }
  };
  var app = document.getElementById('app');
  var peerId = new URLSearchParams(location.search).get('computer');
  var computer = ['localhost', '127.0.0.1'].indexOf(location.hostname) >= 0 && /^[0-9a-f]{64}$/.test(peerId || '');
  var prefix = computer ? '/admin/computers/' + peerId : '';
  var remoteHost = null, filesView = false;
  if (computer) { app.classList.add('pd-app-computer'); }
  var token = null;
  var pwaCookieReady = computer;
  if (!computer) {
    try { token = localStorage.getItem(TOKEN_KEY); } catch (e) { token = null; }
  }
  function ensurePwaAuth() {
    if (computer || !token) { return Promise.resolve(); }
    return api('POST', '/api/pwa/auth').then(function () { pwaCookieReady = true; }).catch(function () {});
  }
  var sessions = [];
  var models = {};
  var current = null;
  var ws = null;
  var wsRetry = 1000;

  /** esc：转义 HTML */
  function esc(s) {
    return String(s == null ? '' : s).replace(/[&<>"']/g, function (c) {
      return { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c];
    });
  }

  function errText(err, fallback) {
    return PdI18n.error(err) || fallback || pdT('网络不太稳定，请稍后重试');
  }

  var toastTimer;
  function toast(msg) {
    var el = document.getElementById('toast');
    el.textContent = PdI18n.error(msg) || String(msg == null ? '' : msg);
    el.classList.add('show');
    clearTimeout(toastTimer);
    toastTimer = setTimeout(function () { el.classList.remove('show'); }, 2000);
  }

  /** api：带令牌调用接口 */
  function api(method, path, body) {
    var headers = computer ? {} : { 'Authorization': 'Bearer ' + token };
    if (body !== undefined) { headers['Content-Type'] = 'application/json'; }
    return PdI18n.fetch(prefix + path, { method: method, headers: headers, body: body !== undefined ? JSON.stringify(body) : undefined }).then(function (res) {
      return res.text().then(function (t) {
        var d = null;
        try { d = t ? JSON.parse(t) : null; } catch (e) { d = null; }
        if (res.status === 401) {
          if (computer) { renderComputerUnavailable(pdT('配对已失效，请重新连接电脑')); }
          else { logout(); }
        }
        if (!res.ok) { throw new Error(PdI18n.error(d && d.message) || pdT('操作失败')); }
        return d;
      });
    }).catch(function (err) {
      throw new Error(errText(err, pdT('操作失败')));
    });
  }

  function logout() {
    token = null;
    pwaCookieReady = false;
    try { localStorage.removeItem(TOKEN_KEY); } catch (e) { /* 忽略 */ }
    if (ws) { ws.close(); }
    renderLogin();
  }

  /** timeText：列表时间 */
  function timeText(ms) {
    if (!ms) { return ''; }
    var d = new Date(ms);
    var now = new Date();
    if (d.toDateString() === now.toDateString()) { return String(d.getHours()).padStart(2, '0') + ':' + String(d.getMinutes()).padStart(2, '0'); }
    var y = new Date(now); y.setDate(now.getDate() - 1);
    if (d.toDateString() === y.toDateString()) { return pdT('昨天'); }
    return (d.getMonth() + 1) + '/' + d.getDate();
  }

  function sizeText(n) {
    if (n < 1024) { return n + ' B'; }
    if (n < 1048576) { return (n / 1024).toFixed(0) + ' KB'; }
    if (n < 1073741824) { return (n / 1048576).toFixed(1) + ' MB'; }
    return (n / 1073741824).toFixed(2) + ' GB';
  }

  function avatar(kind) {
    var tiles = { assistant: 'tile-assistant.svg', ai: 'tile-ai.svg', terminal: 'tile-terminal.svg' };
    var avatars = { claude: 'claude.svg', codex: 'codex.svg', pi: 'pi.svg', dsh: 'dsh.svg', agy: 'agy.svg?v=2' };
    if (tiles[kind]) { return '<img class="pd-avatar" src="/pwa/avatars/' + tiles[kind] + '" alt="' + esc((AGENT[kind] || {}).label || kind) + '">'; }
    if (avatars[kind]) { return '<img class="pd-avatar" src="/pwa/avatars/' + avatars[kind] + '" alt="' + esc((AGENT[kind] && AGENT[kind].label) || kind) + '">'; }
    var a = AGENT[kind] || AGENT.claude;
    return '<div class="pd-avatar" style="background:' + a.color + '">' + (a.icon ? icon(a.icon, 22) : a.short) + '</div>';
  }

  /* ---------- 配对 ---------- */
  function languageButton() {
    return '<select class="pd-bar-btn" data-language aria-label="' + esc(pdT('界面语言')) + '">' + PdI18n.options() + '</select>';
  }

  function renderLogin() {
    app.innerHTML = '<div class="pd-bar"><div class="pd-bar-title">PocketDesk</div>' + languageButton() + '</div>' +
      '<div class="pd-login"><div class="pd-logo">' + icon('monitor', 32) + '</div>' +
      pdH('<div style="font-size:17px;font-weight:600">输入配对码</div>') +
      pdH('<div class="pd-hint">在电脑上打开「配对新手机」，把显示的 8 位配对码填到下面</div>') +
      pdH('<input id="code" maxlength="9" autocomplete="off" autocapitalize="characters" placeholder="XXXX-XXXX" aria-label="配对码">') +
      pdH('<button class="pd-send" id="pair">配对</button><div class="pd-hint" id="pair-hint"></div></div>');
    var btn = document.getElementById('pair');
    btn.onclick = function () {
      var code = document.getElementById('code').value.trim();
      if (code.replace(/[-\s]/g, '').length !== 8) { toast(pdT('请输入 8 位配对码')); return; }
      btn.disabled = true;
      document.getElementById('pair-hint').textContent = pdT('请在电脑上点「允许」');
      PdI18n.fetch('/api/pair', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ code: code, name: pdT('手机浏览器'), platform: 'web' }) })
        .then(function (res) {
          return res.json().catch(function () { return null; }).then(function (d) {
            if (!res.ok) { throw new Error(PdI18n.error(d && d.message) || pdT('配对失败')); }
            return d;
          });
        })
        .then(function (d) {
          token = d.token;
          try { localStorage.setItem(TOKEN_KEY, token); } catch (e) { /* 忽略 */ }
          start();
        }).catch(function (e) {
          btn.disabled = false;
          document.getElementById('pair-hint').textContent = errText(e, pdT('配对失败'));
        });
    };
  }

  /* ---------- 会话列表 ---------- */
  function loadSessions() {
    return api('GET', '/api/sessions').then(function (list) {
      sessions = list.filter(function (s) { return s.kind !== 'terminal' && (!computer || s.kind !== 'assistant'); });
      if (!current && !filesView && !agentForm) { renderList(); }
    });
  }

  function statusSide(s) {
    if (s.state === 'running') { return '<svg class="pd-icon pd-spin" width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round"><path d="M21 12a9 9 0 1 1-6.22-8.56"/></svg>'; }
    if (s.state === 'awaiting') { return pdH('<span class="pd-badge">待确认</span>'); }
    if (s.state === 'error') { return '<span style="color:var(--pd-danger)">' + icon('alert-circle', 16) + '</span>'; }
    return '';
  }

  function renderList() {
    var rows = sessions.map(function (s) {
      var sub = s.state === 'running' ? pdH('<span style="color:var(--pd-accent)">执行中</span>') : esc(s.preview || '');
      return '<button class="pd-row" data-open="' + esc(s.id) + '">' + avatar(s.kind) +
        '<div class="pd-row-main"><div class="pd-row-title">' + esc(s.kind === 'assistant' ? pdT('文件传输助手') : s.title) + '</div><div class="pd-row-sub">' + sub + '</div></div>' +
        '<div class="pd-row-side"><div class="pd-time">' + timeText(s.updatedAt) + '</div>' + statusSide(s) + '</div></button>';
    }).join('');
    if (computer) {
      app.innerHTML = computerBar(remoteHost.name, false) + '<div class="pd-computer-actions">' +
        '<button class="pd-btn" id="computer-files">' + icon('folder', 18) + esc(pdT('文件')) + '</button>' +
        (remoteHost.features.agents && remoteHost.agents.some(function (a) { return a.installed; }) ?
          '<button class="pd-btn pd-btn-primary" id="computer-agent">' + icon('plus', 18) + esc(pdT('新建 Agent 会话')) + '</button>' : '') +
        '</div><div class="pd-scroll">' + (rows || pdH('<div class="pd-empty">暂无会话</div>')) + '</div>';
      document.getElementById('computer-files').onclick = openComputerFiles;
      var newAgent = document.getElementById('computer-agent');
      if (newAgent) { newAgent.onclick = openComputerAgent; }
      return;
    }
    app.innerHTML = '<div class="pd-bar"><div class="pd-bar-title">PocketDesk</div>' +
      '<button class="pd-bar-btn" id="new-ai" title="' + esc(pdT('新建 AI 对话')) + '" aria-label="' + esc(pdT('新建 AI 对话')) + '">' + icon('sparkles', 20) + '</button>' +
      languageButton() + '</div>' +
      '<div class="pd-scroll">' + (rows || pdH('<div class="pd-empty">暂无会话，请在 App 中新建</div>')) + '</div>';
    var newAi = document.getElementById('new-ai');
    if (newAi) {
      newAi.onclick = function () {
        api('POST', '/api/sessions', { kind: 'ai' }).then(function (s) {
          sessions.unshift(s);
          openChat(s.id);
        }).catch(function (e) { toast(e.message); });
      };
    }
  }

  /* ---------- 聊天 ---------- */
  /** newModel：一个会话的消息模型 */
  function newModel(sess) {
    return { sess: sess, items: [], byId: {}, lastSeq: 0, state: sess.state };
  }

  /** apply：把一条事件合并进消息模型 */
  function apply(m, e) {
    if (e.seq <= m.lastSeq) { return; }
    var gap = m.lastSeq > 0 && e.seq > m.lastSeq + 1;
    m.lastSeq = e.seq;
    if (e.type === 'history.cleared') {
      m.items = [];
      m.byId = {};
      m.sess.preview = '';
      return;
    }
    var closeDangling = function () {
      Object.keys(m.byId).forEach(function (k) {
        var x = m.byId[k];
        if (!x) { return; }
        if (k.indexOf('m:') === 0) { x.streaming = false; }
        if (k.indexOf('t:') === 0) { x.done = true; }
      });
    };
    var d = e.data || {};
    var find = function (key) { return m.byId[key]; };
    var add = function (key, item) { m.items.push(item); if (key) { m.byId[key] = item; } };
    switch (e.type) {
      case 'state':
        m.state = d.state;
        if (d.state && d.state !== 'running') { closeDangling(); }
        break;
      case 'msg.user':
        // 新一轮开始：之前的回复不再续写，避免重启后编号重复时新回复并进旧气泡
        if (!d.queued) { Object.keys(m.byId).forEach(function (k) { if (k.indexOf('m:') === 0) { delete m.byId[k]; } }); }
        add(null, { kind: 'user', text: d.text, queued: d.queued, file: d.file });
        break;
      case 'msg.delta':
        var it = find('m:' + d.id);
        if (it) { it.text += d.text || ''; } else { add('m:' + d.id, { kind: 'agent', sk: 'm:' + d.id, text: d.text || '', streaming: true }); }
        break;
      case 'msg.done':
        var dn = find('m:' + d.id);
        if (dn) { dn.text = d.text || dn.text; dn.streaming = false; } else { add('m:' + d.id, { kind: 'agent', sk: 'm:' + d.id, text: d.text || '', streaming: false }); }
        break;
      case 'tool.start':
        var ts = find('t:' + d.id);
        if (ts) {
          if (d.name) { ts.name = d.name; }
          if (d.summary) { ts.summary = d.summary; }
        } else {
          add('t:' + d.id, { kind: 'tool', sk: 't:' + d.id, name: d.name, summary: d.summary || d.name, done: false });
        }
        break;
      case 'tool.update':
        var tu = find('t:' + d.id);
        if (tu && typeof d.output === 'string') { tu.output = d.delta ? ((tu.output || '') + d.output) : d.output; }
        break;
      case 'tool.end':
        var t = find('t:' + d.id);
        if (t) { t.output = d.output || t.output || ''; t.error = d.isError; t.done = true; }
        break;
      case 'approval.request': add('a:' + d.id, { kind: 'approval', id: d.id, summary: d.summary, tool: d.tool, status: 'pending' }); break;
      case 'approval.done':
        var a = find('a:' + d.id);
        if (a) { a.status = d.status; }
        break;
      case 'diff.summary': add(null, { kind: 'diff', files: d.files || [] }); break;
      case 'error':
        closeDangling();
        add(null, { kind: 'sys', text: PdI18n.error(d.message), error: true });
        break;
      case 'system': add(null, { kind: 'sys', text: d.text }); break;
      case 'msg.peer':
        closeDangling();
        add(null, { kind: 'sys', text: (d.from ? d.from + '：' : '') + (d.text || '') });
        break;
      case 'file':
      case 'relay.file':
        var isRelayEv = e.type === 'relay.file';
        if (isRelayEv) { closeDangling(); }
        var isUp = !isRelayEv && d.direction === 'up';
        var rId = d.relayId || '';
        var isRelayed = isRelayEv || !!d.relayed || !!rId;
        var rKey = rId ? ('relay:' + rId) : null;
        if (rKey && find(rKey)) {
          var existingRelay = find(rKey);
          if (d.outboxId) { existingRelay.outboxId = d.outboxId; }
          if (d.sha256) { existingRelay.sha256 = d.sha256; }
          if (d.size) { existingRelay.size = d.size; }
          if (d.outboxId) { existingRelay.status = 'done'; }
          break;
        }
        var dup = null;
        if (!isUp && d.name && d.sha256) {
          var wantSha = String(d.sha256).toLowerCase();
          for (var fi = m.items.length - 1; fi >= 0; fi--) {
            var cand = m.items[fi];
            if (cand.kind === 'file' && cand.dir !== 'up' && cand.name === d.name && cand.sha256 && String(cand.sha256).toLowerCase() === wantSha && (!d.size || !cand.size || cand.size === d.size)) {
              dup = cand;
              break;
            }
          }
        }
        if (dup && (isRelayed || dup.relayId || !dup.outboxId)) {
          if (rKey && !m.byId[rKey]) { m.byId[rKey] = dup; }
          if (!dup.outboxId && d.outboxId) { dup.outboxId = d.outboxId; }
          if (!dup.size && d.size) { dup.size = d.size; }
          if (d.outboxId) { dup.status = 'done'; }
          break;
        }
        add(rKey, {
          kind: 'file', seq: e.seq, dir: isUp ? 'up' : 'down', name: d.name, size: d.size || 0,
          outboxId: d.outboxId || '', sha256: d.sha256 || '', relayId: rId,
          status: (isRelayEv || (rId && !d.outboxId)) ? 'pending' : (rId ? 'done' : '')
        });
        break;
      case 'relay.update':
        var rItem = find('relay:' + d.relayId);
        if (rItem) {
          rItem.status = d.status || rItem.status;
          if (d.outboxId) { rItem.outboxId = d.outboxId; }
          if (d.sha256) { rItem.sha256 = d.sha256; }
          if (d.size) { rItem.size = d.size; }
        }
        break;
    }
    if (gap && current === m.sess.id && !m.catching) {
      m.catching = true;
      api('GET', '/api/sessions/' + encodeURIComponent(m.sess.id) + '/events?after=' + m.lastSeq + '&limit=1000').then(function (evs) {
        m.catching = false;
        (evs || []).forEach(function (ev) { apply(m, ev); });
        if (current === m.sess.id) { renderChat(); }
      }).catch(function () { m.catching = false; });
    }
  }

  function openChat(id) {
    var sess = sessions.filter(function (s) { return s.id === id; })[0];
    if (!sess) { return; }
    var m = models[id] || newModel(sess);
    models[id] = m;
    current = id;
    renderChat();
    api('GET', '/api/sessions/' + encodeURIComponent(id) + '/events?after=' + m.lastSeq + '&limit=2000').then(function (evs) {
      evs.forEach(function (e) { apply(m, e); });
      if (current === id) { renderChat(true); }
      sendHello();
    }).catch(function (e) { toast(e.message); });
  }

  function itemHTML(it, kind) {
    switch (it.kind) {
      case 'user':
        var txt = it.text || '', isLong = txt.length > 260 || txt.split('\n').length > 5;
        return '<div class="pd-line mine"><div class="pd-bubble mine' + (isLong && !it.expanded ? ' clamped' : '') + '">' + esc(txt) +
          (isLong ? '<button class="pd-u-toggle" data-utoggle>' + esc(it.expanded ? pdT('收起') : pdT('展开全部')) + '</button>' : '') +
          '</div></div>' + (it.queued ? pdH('<div class="pd-queued">排队中</div>') : '');
      case 'agent':
        return '<div class="pd-line" data-sk="' + esc(it.sk || '') + '">' + avatar(kind) + '<div class="pd-stack"><div class="pd-bubble agent">' + esc(it.text) + (it.streaming ? ' <span class="pd-cur">▍</span>' : '') + '</div></div></div>';
      case 'tool':
        var ic = it.error ? 'alert-circle' : it.done ? 'check' : 'loader';
        return '<div class="pd-line" data-sk="' + esc(it.sk || '') + '"><div style="width:36px"></div><div class="pd-stack"><button class="pd-tool" data-toggle>' + icon('wrench', 16) + '<code>' + esc(it.summary) + '</code>' + icon(ic, 14) + '</button>' +
          (it.open && it.output ? '<div class="pd-tool-out">' + esc(it.output) + '</div>' : '') + '</div></div>';
      case 'approval':
        var decided = it.status !== 'pending';
        return '<div class="pd-line"><div style="width:36px"></div><div class="pd-card pd-approve"><div class="pd-card-title">' + icon('alert-triangle', 16) + pdH('需要确认</div>') +
          '<pre>' + esc(it.summary) + '</pre>' +
          (decided ? '<div class="pd-decided">' + ({ allowed: pdT('已允许'), denied: pdT('已拒绝'), expired: pdT('已超时，按拒绝处理') }[it.status] || it.status) + '</div>' :
            '<div class="pd-approve-btns"><button class="pd-btn pd-btn-primary" data-approve="' + esc(it.id) + pdH('" data-action="allow">允许</button><button class="pd-btn" data-approve="') + esc(it.id) + pdH('" data-action="deny">拒绝</button></div>') +
            '<button class="pd-always" data-approve="' + esc(it.id) + pdH('" data-action="always">本会话总是允许此类操作</button>')) + '</div></div>';
      case 'diff':
        return pdH('<div class="pd-line"><div style="width:36px"></div><div class="pd-card"><div class="pd-card-title">本轮改动 · ') + it.files.length + pdH(' 个文件</div>') +
          it.files.slice(0, 12).map(function (f) {
            var st = f.status === 'added' ? '<span class="pd-add">+' + f.added + pdH(' 新建</span>') : '<span><span class="pd-add">+' + f.added + '</span> <span class="pd-del">-' + f.removed + '</span></span>';
            return '<div class="pd-diffrow"><code>' + esc(f.path) + '</code>' + st + '</div>';
          }).join('') + '</div></div>';
      case 'sys':
        return '<div class="pd-sys' + (it.error ? ' err' : '') + '">' + esc(it.text) + '</div>';
      case 'relay':
      case 'file':
        var mine = it.dir === 'up';
        var dlHref = it.seq
          ? (prefix + '/api/assistant/file?seq=' + encodeURIComponent(it.seq) + '&dl=1')
          : (it.outboxId ? (prefix + '/api/outbox/' + encodeURIComponent(it.outboxId) + '/file?download=1') : '');
        var dlBtn = dlHref
          ? ('<a class="pd-round" href="' + esc(dlHref) + '" download="' + esc(it.name || 'file') + '"' +
             ' data-dl="' + esc(dlHref) + '"' +
             (it.outboxId ? (' data-dl-outbox="' + esc(it.outboxId) + '"') : '') +
             ' data-dl-name="' + esc(it.name || 'file') + '"' +
             ' aria-label="' + esc(pdT('下载')) + '">' + icon('download', 18) + '</a>')
          : '';
        return '<div class="pd-line' + (mine ? ' mine' : '') + '">' + (mine ? '' : avatar('assistant')) + '<div class="pd-file">' + icon('file', 22) +
          '<div style="min-width:0"><div class="pd-file-name">' + esc(it.name) + '</div><div class="pd-file-sub">' + sizeText(it.size || 0) + (mine ? pdT(' · 已发送到电脑') : '') + '</div></div>' +
          dlBtn + '</div></div>';
    }
    return '';
  }

  function renderChat(scroll) {
    var m = models[current];
    if (!m) { return; }
    var sess = m.sess;
    var chat = document.getElementById('chat');
    var atBottom = !chat || chat.scrollHeight - chat.scrollTop - chat.clientHeight < 80;
    var running = m.state === 'running' || m.state === 'awaiting';
    var sub = sess.kind === 'assistant' ? '' : (sess.kind === 'ai' ? '<small>' + esc(pdT('AI 对话') + (running ? pdT(' · 执行中') : '')) + '</small>' : '<small>' + esc(sess.cwd === '.' ? pdT('工作区根目录') : sess.cwd) + (sess.model ? ' · ' + esc(sess.model) : '') + (running ? pdT(' · 执行中') : '') + '</small>');
    var itemsHTML = m.items.map(function (it, i) { return '<div data-i="' + i + '">' + itemHTML(it, sess.kind) + '</div>'; }).join('');
    if (m.state === 'running') {
      var hasActive = false;
      for (var wi = m.items.length - 1; wi >= 0; wi--) {
        var curIt = m.items[wi];
        if (curIt.kind === 'user') { break; }
        if ((curIt.kind === 'agent' && curIt.streaming) || (curIt.kind === 'tool' && !curIt.done) || (curIt.kind === 'approval' && curIt.status === 'pending')) { hasActive = true; break; }
      }
      if (!hasActive) {
        itemsHTML += '<div class="pd-line">' + avatar(sess.kind) + '<div class="pd-stack"><div class="pd-bubble agent pd-wait"><span class="pd-typing" aria-hidden="true"><i></i><i></i><i></i></span><span>' + esc(pdT('正在等待响应…')) + '</span></div></div></div>';
      }
    }
    if (!chat) {
      var hasInsp = sess.kind !== 'assistant' && sess.kind !== 'terminal';
      app.innerHTML = pdH('<div class="pd-bar"><button class="pd-bar-btn" data-back aria-label="返回">') + icon('chevron-left', 24) + '</button><div class="pd-bar-title" id="title"></div>' +
        (hasInsp ? '<button class="pd-bar-btn" data-insp title="' + esc(pdT('会话检查器')) + '" aria-label="' + esc(pdT('会话检查器')) + '">' + icon('panel-right', 20) + '</button>' : '') +
        (sess.kind === 'assistant' ? pdH('<button class="pd-bar-btn" data-clear-history title="清空传输历史" aria-label="清空传输历史">') + icon('trash', 20) + '</button>' : '') + '</div>' +
        '<div class="pd-chat" id="chat"></div>' +
        '<div class="pd-inputbar">' + (sess.kind === 'assistant' ? pdH('<button class="pd-round" id="attach" aria-label="发送文件">') + icon('paperclip', 22) + '</button><input type="file" id="file" hidden multiple>' : '') +
        pdH('<textarea id="text" rows="1" placeholder="输入消息…" aria-label="消息"></textarea><span id="action"></span></div>');
      chat = document.getElementById('chat');
      bindInput();
    }
    document.getElementById('title').innerHTML = esc(sess.kind === 'assistant' ? pdT('文件传输助手') : sess.title) + sub;
    chat.innerHTML = itemsHTML || pdH('<div class="pd-sys">暂无消息</div>');
    var action = document.getElementById('action');
    var hasText = document.getElementById('text').value.trim() !== '';
    action.innerHTML = running && !hasText && sess.kind !== 'assistant' ? pdH('<button class="pd-round" id="stop" aria-label="打断" style="color:var(--pd-danger)">') + icon('square', 20) + '</button>' : '<button class="pd-send" id="send"' + (hasText ? '' : ' disabled') + pdH('>发送</button>');
    if (scroll || atBottom) { chat.scrollTop = chat.scrollHeight; }
  }

  function bindInput() {
    var ta = document.getElementById('text');
    ta.addEventListener('input', function () {
      ta.style.height = 'auto';
      ta.style.height = Math.min(ta.scrollHeight, 120) + 'px';
      var btn = document.getElementById('send');
      if (btn) { btn.disabled = ta.value.trim() === ''; } else { renderChat(); }
    });
    var file = document.getElementById('file');
    if (file) {
      document.getElementById('attach').onclick = function () { file.click(); };
      file.onchange = function () {
        Array.prototype.forEach.call(file.files, upload);
        file.value = '';
      };
    }
  }

  function send() {
    var ta = document.getElementById('text');
    var text = ta.value.trim();
    if (!text) { return; }
    var sess = models[current].sess;
    var p = sess.kind === 'assistant' ? api('POST', '/api/assistant/messages', { text: text }) : api('POST', '/api/sessions/' + encodeURIComponent(current) + '/messages', { text: text });
    ta.value = '';
    ta.style.height = 'auto';
    renderChat(true);
    p.catch(function (e) { toast(e.message); ta.value = text; });
  }

  /**
   * upload：用断点上传协议把文件发到电脑（每块 8MB）
   */
  function upload(f) {
    var meta = 'filename ' + b64(f.name) + ',filetype ' + b64(f.type || 'application/octet-stream') + ',target ' + b64('assistant');
    toast(pdT('正在发送 ') + f.name);
    PdI18n.fetch('/files/', { method: 'POST', headers: { 'Authorization': 'Bearer ' + token, 'Tus-Resumable': '1.0.0', 'Upload-Length': String(f.size), 'Upload-Metadata': meta } })
      .then(function (res) {
        if (res.status !== 201) { throw new Error(pdT('发送失败')); }
        var loc = res.headers.get('Location');
        var chunk = 8 * 1024 * 1024;
        var step = function (offset) {
          if (offset >= f.size && f.size > 0) { return Promise.resolve(); }
          if (f.size === 0) { return Promise.resolve(); }
          return PdI18n.fetch(loc, { method: 'PATCH', headers: { 'Authorization': 'Bearer ' + token, 'Tus-Resumable': '1.0.0', 'Upload-Offset': String(offset), 'Content-Type': 'application/offset+octet-stream' }, body: f.slice(offset, offset + chunk) })
            .then(function (r) {
              if (r.status !== 204) { throw new Error(pdT('发送失败')); }
              return step(parseInt(r.headers.get('Upload-Offset'), 10));
            });
        };
        return step(0);
      }).then(function () { toast(pdT('已发送 ') + f.name); }).catch(function (e) { toast(errText(e, pdT('发送失败'))); });
  }

  function b64(s) {
    var bytes = new TextEncoder().encode(s);
    var bin = '';
    bytes.forEach(function (b) { bin += String.fromCharCode(b); });
    return btoa(bin);
  }

  function fmtTok(n) {
    n = n || 0;
    if (n >= 1000000) { return (n / 1000000).toFixed(1) + 'M'; }
    if (n >= 1000) { return (n / 1000).toFixed(1) + 'K'; }
    return String(n);
  }

  function openInspectorSheet() {
    if (!current) { return; }
    var sid = current;
    api('GET', '/api/sessions/' + encodeURIComponent(sid) + '/inspector').then(function (d) {
      var env = d.environment || {}, ctx = d.context || {}, bd = ctx.breakdown || {}, ch = d.changes || {};
      var win = Math.max(1, ctx.contextWindow || 200000);
      var wPct = function (v) { return Math.min(100, (v || 0) * 100 / win).toFixed(2) + '%'; };
      var segs = [
        { c: '#3B82F6', l: pdT('对话消息'), v: bd.messages || 0 },
        { c: '#F97316', l: pdT('MCP 工具'), v: bd.mcpTools || 0 },
        { c: '#10B981', l: pdT('系统工具'), v: bd.systemTools || 0 },
        { c: '#EAB308', l: pdT('系统提示词'), v: bd.systemPrompt || 0 },
        { c: '#8B5CF6', l: 'Skills', v: bd.skills || 0 },
        { c: '#64748B', l: pdT('记忆文件'), v: bd.memoryFiles || 0 }
      ];
      var sheet = document.createElement('div');
      sheet.className = 'pd-sheet-scrim';
      sheet.innerHTML = '<div class="pd-sheet">' +
        '<div class="pd-sheet-head"><strong>' + esc(pdT('会话检查器')) + '</strong><button class="pd-bar-btn" data-close-sheet>' + icon('x', 20) + '</button></div>' +
        '<div class="pd-sheet-body">' +
        '<div class="pd-sheet-sec"><div class="pd-sheet-lbl">' + esc(pdT('环境')) + '</div>' +
        '<div>' + esc(env.hostName || '') + '</div><div>' + esc((env.workspaceName || '') + (env.cwd && env.cwd !== '.' ? ' · ' + env.cwd : '')) + '</div>' +
        (env.branch ? '<div class="pd-mono">' + esc(env.branch) + '</div>' : '') + '</div>' +
        '<div class="pd-sheet-sec"><div class="pd-sheet-lbl">' + esc(pdT('上下文')) + ' · ' + (ctx.percent || 0) + '% (' + fmtTok(ctx.usedTokens) + ' / ' + fmtTok(win) + ')</div>' +
        '<div class="pd-ctx-bar">' + segs.map(function (s) { return s.v > 0 ? '<i style="width:' + wPct(s.v) + ';background:' + s.c + '"></i>' : ''; }).join('') + '</div>' +
        segs.map(function (s) { return '<div class="pd-ctx-row"><i style="background:' + s.c + '"></i><span>' + esc(s.l) + '</span><span>' + fmtTok(s.v) + '</span></div>'; }).join('') +
        (ctx.canCompact ? '<button class="pd-btn pd-btn-primary" style="margin-top:8px;width:100%" data-compact>' + esc(pdT('压缩会话（Compact）')) + '</button>' : '') +
        '</div>' +
        '<div class="pd-sheet-sec"><div class="pd-sheet-lbl">' + esc(pdT('文件改动')) + '</div>' +
        '<div><span class="pd-add">+' + (ch.added || 0) + '</span> <span class="pd-del">-' + (ch.removed || 0) + '</span> (' + (ch.count || 0) + ')</div></div>' +
        '</div></div>';
      sheet.onclick = function (ev) {
        if (ev.target === sheet || ev.target.closest('[data-close-sheet]')) { sheet.remove(); return; }
        if (ev.target.closest('[data-compact]')) {
          api('POST', '/api/sessions/' + encodeURIComponent(sid) + '/messages', { text: '/compact' }).then(function () {
            toast(pdT('已发送压缩上下文指令'));
            sheet.remove();
          }).catch(function (er) { toast(er.message); });
        }
      };
      document.body.appendChild(sheet);
    }).catch(function (er) { toast(er.message); });
  }

  function patchPwaStream(model, msg) {
    var chat = document.getElementById('chat');
    if (!chat) { return false; }
    var d = msg.data || {};
    var sk = msg.type === 'tool.update' ? ('t:' + d.id) : ('m:' + d.id);
    var line = chat.querySelector('[data-sk="' + sk + '"]');
    if (!line) { return false; }
    var wait = chat.querySelector('.pd-wait');
    if (wait && wait.closest('.pd-line')) { wait.closest('.pd-line').remove(); }
    var item = model.byId[msg.type === 'tool.update' ? ('t:' + d.id) : ('m:' + d.id)];
    if (!item) { return false; }
    var atBottom = chat.scrollHeight - chat.scrollTop - chat.clientHeight < 96;
    if (item.kind === 'agent') {
      var b = line.querySelector('.pd-bubble.agent');
      if (!b) { return false; }
      b.innerHTML = esc(item.text) + (item.streaming ? ' <span class="pd-cur">▍</span>' : '');
    } else if (item.kind === 'tool') {
      var out = line.querySelector('.pd-tool-out');
      if (out) { out.textContent = item.output || ''; }
    }
    if (atBottom) { chat.scrollTop = chat.scrollHeight; }
    return true;
  }

  /* ---------- 实时事件 ---------- */
  function connect() {
    if (computer ? !remoteHost : !token) { return; }
    var proto = location.protocol === 'https:' ? 'wss:' : 'ws:';
    ws = new WebSocket(proto + '//' + location.host + prefix + '/ws' + (computer ? '' : '?token=' + encodeURIComponent(token)));
    ws.onopen = function () { wsRetry = 1000; sendHello(); };
    ws.onmessage = function (ev) {
      var m;
      try { m = JSON.parse(ev.data); } catch (e) { return; }
      if (m.type === 'ping') { ws.send(JSON.stringify({ type: 'ping' })); return; }
      if (m.type === 'ready') {
        if (current && models[current]) {
          var curM = models[current];
          api('GET', '/api/sessions/' + encodeURIComponent(current) + '/events?after=' + curM.lastSeq + '&limit=2000').then(function (evs) {
            (evs || []).forEach(function (ev) { apply(curM, ev); });
            if (current === curM.sess.id) { renderChat(); }
          }).catch(function () {});
        }
        scheduleList();
        return;
      }
      if (m.session) {
        var model = models[m.session];
        if (model) {
          apply(model, m);
          if (current === m.session) {
            if ((m.type === 'msg.delta' || m.type === 'msg.done' || m.type === 'tool.update') && patchPwaStream(model, m)) { /* 增量修补完成 */ }
            else { renderChat(); }
          }
        }
        if (m.type === 'history.cleared' || m.type === 'state' || m.type === 'msg.done' || m.type === 'msg.user' || m.type === 'msg.peer' || m.type === 'relay.file' || m.type === 'approval.request' || m.type === 'file') { scheduleList(); }
      } else if (/^session\./.test(m.type) || m.type === 'outbox.new') {
        scheduleList();
      }
    };
    ws.onclose = function () {
      ws = null;
      if (computer ? !remoteHost : !token) { return; }
      if (computer) { scheduleList(); }
      setTimeout(connect, wsRetry);
      wsRetry = Math.min(wsRetry * 2, 30000);
    };
  }

  function sendHello() {
    if (!ws || ws.readyState !== 1) { return; }
    var cursors = {};
    Object.keys(models).forEach(function (k) { cursors[k] = models[k].lastSeq; });
    ws.send(JSON.stringify({ type: 'hello', cursors: cursors }));
  }

  var listTimer;
  function scheduleList() {
    clearTimeout(listTimer);
    listTimer = setTimeout(function () {
      loadSessions().catch(function (e) { toast(e.message); });
    }, 300);
  }

  /* ---------- 交互 ---------- */
  document.addEventListener('click', function (e) {
    var t = e.target.closest('[data-open],[data-back],[data-approve],[data-toggle],[data-utoggle],[data-insp],[data-dl],[data-relay-accept],[data-relay-ignore],[data-clear-history],[data-language],#send,#stop');
    if (!t) { return; }

    if (t.dataset.open) { openChat(t.dataset.open); return; }
    if (t.hasAttribute('data-back')) { current = null; loadSessions(); renderList(); return; }
    if (t.hasAttribute('data-insp')) { openInspectorSheet(); return; }
    if (t.hasAttribute('data-utoggle')) {
      var ui = +t.closest('[data-i]').dataset.i;
      var uit = models[current].items[ui];
      uit.expanded = !uit.expanded;
      renderChat();
      return;
    }
    if (t.hasAttribute('data-clear-history')) {
      if (window.confirm(pdT('清空传输历史？这会清空所有设备上的传输聊天记录，已收发的文件会保留。'))) {
        api('DELETE', '/api/assistant/events').then(function (event) {
          if (models.assistant) { apply(models.assistant, event); }
          if (current === 'assistant') { renderChat(true); }
        }).catch(function (er) { toast(er.message); });
      }
      return;
    }
    if (t.id === 'send') { send(); return; }
    if (t.id === 'stop') { api('POST', '/api/sessions/' + encodeURIComponent(current) + '/interrupt').catch(function (er) { toast(er.message); }); return; }
    if (t.dataset.approve) {
      api('POST', '/api/approvals/' + encodeURIComponent(t.dataset.approve), { action: t.dataset.action }).catch(function (er) { toast(er.message); });
      return;
    }
    if (t.hasAttribute('data-toggle')) {
      var i = +t.closest('[data-i]').dataset.i;
      var it = models[current].items[i];
      it.open = !it.open;
      renderChat();
      return;
    }
    if (t.dataset.relayAccept) {
      toast(pdT('正在接收…'));
      api('POST', '/api/assistant/relays/' + encodeURIComponent(t.dataset.relayAccept) + '/accept')
        .then(function () { toast(pdT('已接收')); openChat('assistant'); })
        .catch(function (er) { toast(errText(er)); });
      return;
    }
    if (t.dataset.relayIgnore) {
      api('POST', '/api/assistant/relays/' + encodeURIComponent(t.dataset.relayIgnore) + '/ignore')
        .then(function () { toast(pdT('已忽略')); })
        .catch(function (er) { toast(errText(er)); });
      return;
    }
    if (t.dataset.dl) {
      var outboxId = t.dataset.dlOutbox || '';
      var dlName = t.dataset.dlName || 'file';
      if (pwaCookieReady || computer) {
        toast(pdT('开始下载 ') + dlName);
        if (outboxId) {
          api('POST', '/api/outbox/' + encodeURIComponent(outboxId) + '/ack').catch(function () {});
        }
        return;
      }
      e.preventDefault();
      download(t.dataset.dl, outboxId, dlName);
    }
  });

  var composing = false, composeEnd = 0;
  document.addEventListener('compositionstart', function () { composing = true; });
  document.addEventListener('compositionend', function () { composing = false; composeEnd = Date.now(); });
  document.addEventListener('keydown', function (e) {
    var ime = e.isComposing || e.keyCode === 229 || composing || Date.now() - composeEnd < 100;
    if (e.target.id === 'text' && e.key === 'Enter' && !e.shiftKey && !ime) {
      e.preventDefault();
      send();
    }
  });

  /** download：当原生直链 Cookie 尚未就绪时用 Bearer 请求下载兜底并确认收到 */
  function download(href, outboxId, fallbackName) {
    var headers = computer ? {} : { 'Authorization': 'Bearer ' + token };
    PdI18n.fetch(href, { headers: headers }).then(function (res) {
      if (!res.ok) { throw new Error(pdT('下载失败')); }
      var cd = res.headers.get('Content-Disposition') || '';
      var mUtf8 = /filename\*=UTF-8''([^;]+)/i.exec(cd);
      var mPlain = /filename="([^"]+)"/i.exec(cd);
      var name = mUtf8 ? decodeURIComponent(mUtf8[1]) : (mPlain ? mPlain[1] : (fallbackName || 'file'));
      return res.blob().then(function (b) {
        var a = document.createElement('a');
        a.href = URL.createObjectURL(b);
        a.download = name;
        a.style.display = 'none';
        document.body.appendChild(a);
        a.click();
        a.remove();
        setTimeout(function () { URL.revokeObjectURL(a.href); }, 10000);
        if (outboxId) {
          return api('POST', '/api/outbox/' + encodeURIComponent(outboxId) + '/ack').catch(function () {});
        }
      });
    }).then(function () { toast(pdT('已保存')); }).catch(function (e) { toast(errText(e, pdT('下载失败'))); });
  }

  /* ---------- 电脑互连 ---------- */
  var agentForm = false, fileGeneration = 0;

  function computerBar(name, back) {
    var label = esc(pdT('返回'));
    return '<div class="pd-bar"><div class="pd-bar-title">' + esc(name) + '</div>' +
      (back ? '<button class="pd-bar-btn" id="computer-back" aria-label="' + label + '">' + icon('chevron-left', 24) + '</button>' :
        '<a class="pd-bar-btn" href="/admin/#settings/devices" aria-label="' + label + '">' + icon('chevron-left', 24) + '</a>') + '</div>';
  }

  function exitComputerView() {
    fileGeneration++;
    filesView = false;
    agentForm = false;
    renderList();
  }

  function renderComputerUnavailable(message) {
    remoteHost = null;
    if (ws) { ws.close(); }
    fileGeneration++;
    filesView = agentForm = false;
    current = null;
    app.innerHTML = computerBar('PocketDesk', false) + '<div class="pd-empty">' + esc(message) +
      '<div><button class="pd-btn" id="computer-retry">' + esc(pdT('重试')) + '</button></div></div>';
    document.getElementById('computer-retry').onclick = start;
  }

  function openComputerAgent() {
    agentForm = true;
    app.innerHTML = computerBar(pdT('新建 Agent 会话'), true) + '<div class="pd-scroll"></div>';
    document.getElementById('computer-back').onclick = exitComputerView;
    var area = app.querySelector('.pd-scroll');
    api('GET', '/api/ws').then(function (workspaces) {
      if (!area.isConnected) { return; }
      var agents = remoteHost.agents.filter(function (a) { return a.installed; });
      var folders = workspaces.filter(function (w) { return !w.system; });
      if (!folders.length) { folders = workspaces; }
      var form = document.createElement('form');
      form.className = 'pd-computer-form';
      form.innerHTML = '<label>Agent<select name="kind" required>' + agents.map(function (a) {
        return '<option value="' + esc(a.kind) + '">' + esc(a.label) + '</option>';
      }).join('') + '</select></label><label>' + esc(pdT('工作区')) + '<select name="workspace" required>' + folders.map(function (w) {
        return '<option value="' + esc(w.id) + '"' + (w.isDefault ? ' selected' : '') + '>' + esc(pdT(w.name)) + '</option>';
      }).join('') + '</select></label><button class="pd-btn pd-btn-primary" type="submit">' + esc(pdT('创建')) + '</button>';
      area.appendChild(form);
      form.onsubmit = function (e) {
        e.preventDefault();
        var submit = form.querySelector('button');
        var folder = folders.find(function (w) { return w.id === form.elements.workspace.value; });
        if (!folder || submit.disabled) { return; }
        submit.disabled = true;
        api('POST', '/api/sessions', { kind: form.elements.kind.value, workspaceId: folder.id, cwd: folder.system ? (folder.home || '.') : '.' })
          .then(function (session) {
            if (!form.isConnected) { return; }
            if (!sessions.some(function (s) { return s.id === session.id; })) { sessions.unshift(session); }
            agentForm = false;
            openChat(session.id);
          }).catch(function (e) { toast(e.message); submit.disabled = false; });
      };
    }).catch(function (e) { toast(e.message); });
  }

  function fileRow(iconName, name, action, detail) {
    var button = document.createElement('button');
    button.type = 'button';
    button.className = 'pd-row pd-computer-row';
    button.innerHTML = icon(iconName, 20) + '<span class="pd-row-main"><span class="pd-row-title">' +
      esc(name) + '</span></span>' + (detail ? '<span class="pd-row-sub">' + esc(detail) + '</span>' : '');
    button.onclick = action;
    return button;
  }

  function openComputerFiles() {
    filesView = true;
    var generation = ++fileGeneration;
    app.innerHTML = computerBar(pdT('文件'), true) + '<div class="pd-scroll" id="computer-file-list"></div>';
    document.getElementById('computer-back').onclick = exitComputerView;
    api('GET', '/api/ws').then(function (workspaces) {
      if (generation !== fileGeneration) { return; }
      var list = document.getElementById('computer-file-list');
      workspaces.forEach(function (workspace) {
        list.appendChild(fileRow('folder', pdT(workspace.name), function () {
          openComputerDir(workspace, workspace.home || '.', openComputerFiles);
        }, workspace.readOnly ? pdT('只读') : ''));
      });
    }).catch(function (e) { toast(e.message); });
  }

  function openComputerDir(workspace, path, back) {
    var generation = ++fileGeneration;
    app.innerHTML = computerBar(path === '.' ? pdT(workspace.name) : path, true) +
      '<div class="pd-computer-actions" id="computer-file-actions" hidden></div><div class="pd-scroll" id="computer-file-list"></div>';
    document.getElementById('computer-back').onclick = back;
    var base = '/api/ws/' + encodeURIComponent(workspace.id);
    api('GET', base + '/list?path=' + encodeURIComponent(path)).then(function (data) {
      if (generation !== fileGeneration) { return; }
      var list = document.getElementById('computer-file-list');
      var reload = function () { openComputerDir(workspace, path, back); };
      var writable = !data.readOnly && remoteHost.features.fileEdit;
      (data.entries || []).forEach(function (entry) {
        list.appendChild(fileRow(entry.isDir ? 'folder' : 'file', entry.name, function () {
          if (entry.isDir) { openComputerDir(workspace, entry.path, reload); }
          else { openComputerFile(base, entry, writable, reload); }
        }, entry.isDir ? '' : sizeText(entry.size)));
      });
      if (!list.childElementCount) { list.innerHTML = '<div class="pd-empty">' + esc(pdT('文件夹为空')) + '</div>'; }
      if (writable) { computerFileActions(base, path, reload, generation); }
    }).catch(function (e) { toast(e.message); });
  }

  function computerFileActions(base, path, reload, generation) {
    var actions = document.getElementById('computer-file-actions');
    actions.hidden = false;
    actions.innerHTML = '<button class="pd-btn" id="computer-upload">' + icon('upload', 18) + esc(pdT('上传文件')) + '</button>' +
      '<input type="file" id="computer-upload-picker" hidden><button class="pd-btn" id="computer-mkdir">' +
      icon('folder-plus', 18) + esc(pdT('新建文件夹')) + '</button>';
    var picker = document.getElementById('computer-upload-picker');
    document.getElementById('computer-upload').onclick = function () { picker.click(); };
    picker.onchange = function () {
      var file = picker.files[0];
      if (!file) { return; }
      var rel = path === '.' ? file.name : path + '/' + file.name;
      var upload = document.getElementById('computer-upload');
      upload.disabled = true;
      computerFileRequest(base + '/file?create=1&path=' + encodeURIComponent(rel), { method: 'PUT', body: file, headers: { 'If-None-Match': '*' } })
        .then(function () { if (generation === fileGeneration) { reload(); } }).catch(function (e) {
          toast(e.message);
          upload.disabled = false;
          picker.value = '';
        });
    };
    document.getElementById('computer-mkdir').onclick = function () {
      var name = window.prompt(pdT('新建文件夹'));
      if (!name || !name.trim()) { return; }
      api('POST', base + '/ops', { op: 'mkdir', path: path, name: name.trim() })
        .then(function () { if (generation === fileGeneration) { reload(); } }).catch(function (e) { toast(e.message); });
    };
  }

  function computerFileRequest(path, options) {
    return PdI18n.fetch(prefix + path, options).then(function (res) {
      if (res.status === 401) { renderComputerUnavailable(pdT('配对已失效，请重新连接电脑')); }
      if (res.ok) { return res; }
      return res.json().catch(function () { return {}; }).then(function (err) {
        throw new Error(PdI18n.error(err.message) || pdT('操作失败'));
      });
    }).catch(function (err) {
      throw new Error(errText(err, pdT('操作失败')));
    });
  }

  function openComputerFile(base, entry, writable, back) {
    var generation = ++fileGeneration;
    var path = base + '/file?path=' + encodeURIComponent(entry.path);
    app.innerHTML = computerBar(entry.name, true) + '<div class="pd-computer-actions">' +
      '<a class="pd-btn" download="' + esc(entry.name) + '" href="' + esc(prefix + path + '&download=1') + '">' + icon('download', 18) +
      esc(pdT('下载')) + '</a><button class="pd-btn" id="computer-save" hidden>' + esc(pdT('保存')) + '</button></div>' +
      '<div class="pd-scroll pd-computer-edit"></div>';
    document.getElementById('computer-back').onclick = back;
    if (entry.size > 2 * 1024 * 1024) { return; }
    computerFileRequest(path).then(async function (res) {
      var length = Number(res.headers.get('Content-Length'));
      if (!res.headers.has('Content-Length') || length > 2 * 1024 * 1024) { return; }
      var data = await res.arrayBuffer();
      if (generation !== fileGeneration) { return; }
      var value;
      try { value = new TextDecoder('utf-8', { fatal: true, ignoreBOM: true }).decode(data); } catch (_) { return; }
      if (value.indexOf('\u0000') !== -1) { return; }
      var editor = document.createElement('textarea');
      editor.value = value;
      editor.setAttribute('aria-label', entry.name);
      editor.spellcheck = false;
      var etag = res.headers.get('ETag');
      editor.readOnly = !writable || !etag;
      document.querySelector('.pd-computer-edit').appendChild(editor);
      if (editor.readOnly) { return; }
      var save = document.getElementById('computer-save');
      save.hidden = false;
      save.disabled = true;
      editor.oninput = function () { save.disabled = false; };
      save.onclick = function () {
        save.disabled = true;
        editor.readOnly = true;
        var text = editor.value;
        if (value.indexOf('\r\n') !== -1 && value.replace(/\r\n/g, '').indexOf('\n') === -1) { text = text.replace(/\n/g, '\r\n'); }
        computerFileRequest(path, { method: 'PUT', headers: { 'If-Match': etag }, body: text })
          .then(function (updated) {
            etag = updated.headers.get('ETag');
            value = text;
            toast(pdT('已保存'));
          }).catch(function (e) {
            toast(e.message);
            save.disabled = false;
          }).finally(function () { editor.readOnly = !etag; });
      };
    }).catch(function (e) { toast(e.message); });
  }

  function start() {
    if (computer) {
      api('GET', '/api/host').then(function (host) {
        remoteHost = host;
        return loadSessions();
      }).then(connect).catch(function (e) {
        renderComputerUnavailable(errText(e));
      });
      return;
    }
    ensurePwaAuth().then(loadSessions).then(connect).catch(function (e) { toast(e.message); });
  }

  if (computer || token) { start(); } else { renderLogin(); }
})();
