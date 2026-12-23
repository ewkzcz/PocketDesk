/**
 * 文档增强阅读：AI 增强阅读（悬浮聚合面板、光点悬停提示、上一个/下一个批注、追问、缓存）、
 * 右侧悬浮大纲导航、左侧顶级标题悬浮导航、左侧悬浮可拖拽缩放问 AI 小弹窗。
 */
(function () {
  'use strict';

  var pdT = PdI18n.text;
  var A = window.PDDocAssist = {};
  var ctx = null;
  var annoCache = {};
  var annoOpenState = {}; // id -> 0(collapsed) | 1(question) | 2(answer)
  var annoBusy = {};
  var readState = { open: false, id: '' };
  var qaiState = {
    open: false,
    x: null,
    y: null,
    w: 640,
    h: 360
  };
  var floatOutlineOpen = false;
  var topLevelOpen = false;
  var quickMenuOpen = false;
  var dotsVisible = true;
  var pendingCtx = null;
  var autoVisTimer = null;
  var hideTimers = {};
  var resizeTimer = null;
  var webBridge = { rectsById: {}, seq: 0, scrollTop: 0, scrollHeight: 0, clientHeight: 0 };

  var DEFAULT_MODES = [
    { id: 'terms', name: '专有名词精解', builtIn: true, prompt: '聚焦陌生专有名词、技术缩写、核心术语、协议、寄存器、函数名与关键概念；不要对章节标题或整段大意做空泛总结。每个锚点只取文档中精确出现的名词或短词本体（2～24字），围绕它优先问「是什么？」，再结合「为什么？」「怎么工作？」「在本文/本实验里有什么用？」组合成 1～3 个连贯问题（可含多个问号，不要拆成多个词条）。作答尽量用无序列表「- **关键词**：内容」，内容涉及多个方面时可用「##### **小标题**」分成多组无序列表（不必限制在单个列表内），讲清概念、原理、作用或易错点。' },
    { id: 'deep', name: '重难点深挖', builtIn: true, prompt: '聚焦文档中最容易混淆的底层原理、隐含前置知识、状态流转、时序约束、边界条件与常见工程误区，跳过显而易见的常识性描述。每个锚点精准落在关键机制、重要参数、协议字段、关键函数或核心断言上，围绕「为什么这样设计？」「如果不这样处理会怎样？」「和相近机制有什么本质区别？」提 1～3 个有深度的连贯问题。作答尽量用无序列表「- **关键词**：内容」，内容较多时可用「##### **小标题**」（如「##### **核心机制**」「##### **易错点**」）分成多组列表，把因果关系与避坑点讲透。' },
    { id: 'interview', name: '面试考纲提炼', builtIn: true, prompt: '围绕技术面试高频考点、核心概念辨析、关键参数阈值、性能复杂度与架构取舍进行深度提炼；避免脱离正文泛泛背八股文。锚点定位高频必考术语、核心组件、关键算法或系统指标上，提问紧扣「底层怎么实现？」「适用什么场景？」「和同类方案对比优缺点是什么？」等 1～3 个面试追问。作答尽量用无序列表「- **关键词**：内容」，按考点维度可用「##### **小标题**」（如「##### **实现原理**」「##### **方案对比**」「##### **高频追问**」）分成多组列表，直击得分要点。' },
    { id: 'beginner', name: '通俗入门拆解', builtIn: true, prompt: '面向零基础或跨领域读者，扫清晦涩概念、公式与工程黑话带来的阅读门槛；把抽象术语转成日常大白话与生活化类比，严禁再用更生僻的术语去解释术语。锚点优先选最让人卡壳的缩写词、行话或核心步骤名，围绕「用人话讲这是啥？」「就像生活里的什么？」「在这里具体干嘛用的？」提 1～3 个接地气的问题。作答尽量用无序列表「- **关键词**：内容」，可按需要用「##### **小标题**」分成多组列表（如「##### **一句话人话**」「##### **生活类比**」「##### **实际作用**」），让人一眼看懂。' }
  ];

  A.init = function (c) {
    ctx = c;
    dotsVisible = c.load('pd.annoDotsVisible', true) !== false;
    var savedWin = c.load('pd.qaiWin', null);
    if (savedWin && typeof savedWin === 'object') {
      var legacyDefault = typeof savedWin.w === 'number' && typeof savedWin.h === 'number' &&
        Math.abs(savedWin.w - 390) <= 2 && Math.abs(savedWin.h - 460) <= 2;
      if (!legacyDefault) {
        if (typeof savedWin.w === 'number') { qaiState.w = Math.max(320, savedWin.w); }
        if (typeof savedWin.h === 'number') { qaiState.h = Math.max(200, savedWin.h); }
      }
      if (typeof savedWin.x === 'number') { qaiState.x = savedWin.x; }
      if (typeof savedWin.y === 'number') { qaiState.y = savedWin.y; }
    }
    if (typeof window !== 'undefined' && window.addEventListener) {
      window.addEventListener('resize', function () {
        clearTimeout(resizeTimer);
        resizeTimer = setTimeout(function () {
          var view = ctx && ctx.documentView && ctx.documentView();
          if (view && ctx.documentActive(view)) {
            renderAnnotations(view);
            requestWebLocations(view);
            if (readState.open) { syncReadingPop(view); }
            if (floatOutlineOpen) { syncFloatOutlinePop(view); }
          }
        }, 160);
      });
    }
  };

  function esc(s) { return ctx.esc(s); }
  function icon(n, s) { return ctx.icon(n, s); }

  /* ---------- AI 增强阅读设置（与电脑端设置、App 共用同一份配置） ---------- */

  function annoCfg() {
    var raw = (ctx && ctx.annotationConfig && ctx.annotationConfig()) || {};
    var modes = Array.isArray(raw.modes) && raw.modes.length ? raw.modes.map(function (m, i) {
      return {
        id: String(m.id || ('m' + i)),
        name: String(m.name || ''),
        prompt: String(m.prompt || ''),
        builtIn: !!m.builtIn
      };
    }) : DEFAULT_MODES.slice();
    return {
      autoOnFirstOpen: !!raw.autoOnFirstOpen,
      explainOnDoubleTap: raw.explainOnDoubleTap !== false,
      density: (raw.density === 'low' || raw.density === 'medium' || raw.density === 'high') ? raw.density : 'high',
      activeModeId: String(raw.activeModeId || modes[0].id),
      modes: modes
    };
  }

  function activeMode(cfg) {
    cfg = cfg || annoCfg();
    for (var i = 0; i < cfg.modes.length; i++) {
      if (cfg.modes[i].id === cfg.activeModeId) { return cfg.modes[i]; }
    }
    return cfg.modes[0] || DEFAULT_MODES[0];
  }

  function densityLabel(d) {
    return d === 'low' ? pdT('精简') : (d === 'medium' ? pdT('适中') : pdT('密集'));
  }

  function persistCfg(cfg) {
    if (!ctx || !ctx.saveAnnotationConfig) { return Promise.reject(new Error(pdT('保存失败'))); }
    return ctx.saveAnnotationConfig({
      autoOnFirstOpen: !!cfg.autoOnFirstOpen,
      explainOnDoubleTap: !!cfg.explainOnDoubleTap,
      density: cfg.density,
      activeModeId: cfg.activeModeId,
      modes: cfg.modes.map(function (m) { return { id: m.id, name: m.name, prompt: m.prompt, builtIn: !!m.builtIn }; })
    });
  }

  function syncHeaderToggles() {
    if (!ctx || !ctx.documentView) { return; }
    var cfg = annoCfg();
    var autoBtn = document.getElementById('doc-anno-auto-toggle');
    if (autoBtn) {
      autoBtn.classList.toggle('active', cfg.autoOnFirstOpen);
      autoBtn.setAttribute('aria-pressed', cfg.autoOnFirstOpen ? 'true' : 'false');
    }
    var dblBtn = document.getElementById('doc-anno-dbl-toggle');
    if (dblBtn) {
      dblBtn.classList.toggle('active', cfg.explainOnDoubleTap);
      dblBtn.setAttribute('aria-pressed', cfg.explainOnDoubleTap ? 'true' : 'false');
    }
  }

  A.isAutoAnnoEnabled = function () { return annoCfg().autoOnFirstOpen; };
  A.isAutoOnFirstOpen = A.isAutoAnnoEnabled;
  A.isDoubleTapEnabled = function () { return annoCfg().explainOnDoubleTap; };

  A.toggleAutoOnFirstOpen = function (view) {
    if (!ctx) { return; }
    var cfg = annoCfg();
    cfg.autoOnFirstOpen = !cfg.autoOnFirstOpen;
    persistCfg(cfg).then(function () {
      syncHeaderToggles();
      ctx.toast(pdT(cfg.autoOnFirstOpen ? '已开启：首次阅读自动生成 AI 增强阅读' : '已关闭：首次阅读自动生成'));
      if (cfg.autoOnFirstOpen && view && ctx.documentActive(view)) { A.syncAnnotations(view, true); }
    }).catch(function (er) { ctx.toast((er && er.message) || pdT('保存失败')); });
  };

  A.toggleExplainOnDoubleTap = function () {
    if (!ctx) { return; }
    var cfg = annoCfg();
    cfg.explainOnDoubleTap = !cfg.explainOnDoubleTap;
    persistCfg(cfg).then(function () {
      syncHeaderToggles();
      ctx.toast(pdT(cfg.explainOnDoubleTap ? '已开启：双击正文生成定点解读' : '已关闭：双击正文生成定点解读'));
    }).catch(function (er) { ctx.toast((er && er.message) || pdT('保存失败')); });
  };

  A.markConfigChanged = function () {
    // 侧重模式或密度变化后把所有已生成文档的签名标为过期，下次自动按新设置重新生成
    if (!ctx) { return; }
    var map = ctx.load('pd.annoSigMap', {}) || {};
    Object.keys(map).forEach(function (k) { map[k] = '__stale__'; });
    ctx.save('pd.annoSigMap', map);
  };

  function cfgSig() {
    var c = annoCfg();
    return c.activeModeId + '|' + c.density;
  }

  function isStale(view) {
    if (!ctx || !view) { return false; }
    var map = ctx.load('pd.annoSigMap', {}) || {};
    var old = map[docKey(view)];
    return old != null && old !== cfgSig();
  }

  function markDocSig(view) {
    if (!ctx || !view) { return; }
    var map = ctx.load('pd.annoSigMap', {}) || {};
    map[docKey(view)] = cfgSig();
    ctx.save('pd.annoSigMap', map);
  }
  A.markDocSig = markDocSig;

  function docKey(view) {
    return view ? (view.ws + '\0' + view.file) : '';
  }

  function clearAnnotationDOM() {
    var body = document.getElementById('doc-preview-body');
    if (!body) { return; }
    var layer = body.querySelector('#pd-anno-layer');
    if (layer) { layer.innerHTML = ''; }
    Array.prototype.forEach.call(body.querySelectorAll('.pd-anno-host'), function (el) {
      el.classList.remove('pd-anno-host');
    });
  }

  function normText(s) {
    return String(s || '').replace(/\s+/g, ' ').trim().toLowerCase();
  }

  function escapeRe(s) { return s.replace(/[.*+?^${}()|[\]\\]/g, '\\$&'); }

  function findAnchorBlock(body, anchorText) {
    var blocks = Array.prototype.slice.call(body.querySelectorAll('h1,h2,h3,h4,h5,h6,p,li,blockquote,pre,td,th'));
    if (!blocks.length) { return null; }
    var target = normText(anchorText);
    if (!target) { return blocks[0]; }
    var short = target.slice(0, Math.min(24, target.length));
    for (var i = 0; i < blocks.length; i++) {
      if (blocks[i].closest('.pd-anno-layer, .pd-anno-card')) { continue; }
      var bt = normText(blocks[i].innerText || blocks[i].textContent);
      if (!bt) { continue; }
      if (bt.indexOf(target) >= 0 || target.indexOf(bt) >= 0) {
        return blocks[i];
      }
    }
    for (var j = 0; j < blocks.length; j++) {
      if (blocks[j].closest('.pd-anno-layer, .pd-anno-card')) { continue; }
      var bt2 = normText(blocks[j].innerText || blocks[j].textContent);
      if (bt2 && short.length >= 4 && bt2.indexOf(short) >= 0) {
        return blocks[j];
      }
    }
    var words = target.split(/[^a-z0-9一-鿿]+/).filter(function (w) { return w.length >= 2; });
    var best = null, bestScore = 0;
    for (var k = 0; k < blocks.length; k++) {
      if (blocks[k].closest('.pd-anno-layer, .pd-anno-card')) { continue; }
      var bt3 = normText(blocks[k].innerText || blocks[k].textContent);
      if (!bt3) { continue; }
      var score = 0;
      for (var w = 0; w < words.length; w++) {
        if (bt3.indexOf(words[w]) >= 0) { score++; }
      }
      if (score > bestScore) { bestScore = score; best = blocks[k]; }
    }
    return bestScore > 0 ? best : null;
  }

  function locateWebAnchor(body, itemId) {
    var pos = itemId ? webBridge.rectsById[itemId] : null;
    if (!pos) { return null; }
    var frame = document.getElementById('pd-browser-iframe');
    if (!frame) { return null; }
    var fr = frame.getBoundingClientRect();
    var br = body.getBoundingClientRect();
    if (!fr.width || !fr.height) { return null; }
    if (pos.top < 4 || pos.top > fr.height - 4 || pos.left < 0 || pos.left > fr.width + 24) {
      return null;
    }
    return {
      left: Math.max(8, Math.min(br.width - 10, (fr.left - br.left) + pos.left)),
      top: (fr.top - br.top) + pos.top
    };
  }

  /** locateAnchor：在正文任意位置（段落、代码块、表格、HTML 嵌入页等）找到名词原文，返回相对正文内容的位置 */
  function locateAnchor(body, anchorText, itemId) {
    if (!body) { return null; }
    if (body.classList.contains('pd-doc-web-body')) {
      return locateWebAnchor(body, itemId);
    }
    var target = String(anchorText || '').trim();
    if (!target) { return null; }
    var md = body.querySelector('.pd-md') || body;
    var walker = document.createTreeWalker(md, NodeFilter.SHOW_TEXT, {
      acceptNode: function (node) {
        if (!node.nodeValue || !node.nodeValue.length) { return NodeFilter.FILTER_REJECT; }
        var p = node.parentElement;
        if (!p || p.closest('.pd-anno-layer, .pd-anno-card, .pd-anno-tip, button, script, style')) { return NodeFilter.FILTER_REJECT; }
        return NodeFilter.FILTER_ACCEPT;
      }
    });
    var nodes = [], full = '', node;
    while ((node = walker.nextNode())) {
      nodes.push({ node: node, start: full.length, end: full.length + node.nodeValue.length });
      full += node.nodeValue;
    }
    if (!full) { return null; }
    var parts = target.split(/\s+/).filter(Boolean).map(escapeRe);
    var re = parts.length ? new RegExp(parts.join('\\s+'), 'i') : null;
    var m = re ? re.exec(full) : null;
    var startPos = -1, endPos = -1;
    if (m) {
      startPos = m.index;
      endPos = m.index + Math.max(1, m[0].length - 1);
    } else {
      var tight = target.replace(/\s+/g, '').toLowerCase();
      if (tight.length >= 2) {
        var map = [], ns = '';
        for (var ci = 0; ci < full.length; ci++) {
          var ch = full[ci];
          if (!/\s/.test(ch)) { map.push(ci); ns += ch.toLowerCase(); }
        }
        var hit = ns.indexOf(tight);
        if (hit >= 0 && hit + tight.length - 1 < map.length) {
          startPos = map[hit];
          endPos = map[hit + tight.length - 1];
        }
      }
    }
    var br = body.getBoundingClientRect();
    if (startPos >= 0) {
      function findNode(pos) {
        var lo = 0, hi = nodes.length - 1, ans = 0;
        while (lo <= hi) {
          var mid = (lo + hi) >> 1;
          if (nodes[mid].start <= pos) { ans = mid; lo = mid + 1; } else { hi = mid - 1; }
        }
        return nodes[ans];
      }
      var sn = findNode(startPos), en = findNode(endPos);
      try {
        var range = document.createRange();
        range.setStart(sn.node, Math.max(0, Math.min(sn.node.nodeValue.length, startPos - sn.start)));
        range.setEnd(en.node, Math.max(0, Math.min(en.node.nodeValue.length, endPos - en.start + 1)));
        var rects = range.getClientRects();
        var rect = rects && rects.length ? rects[rects.length - 1] : range.getBoundingClientRect();
        if (rect && (rect.width || rect.height)) {
          return {
            left: rect.right - br.left + body.scrollLeft,
            top: rect.top - br.top + body.scrollTop
          };
        }
      } catch (_) { /* 跨节点范围失败时退回段落定位 */ }
    }
    var block = findAnchorBlock(body, target);
    if (!block) { return null; }
    var blockRect = block.getBoundingClientRect();
    return {
      left: blockRect.right - br.left + body.scrollLeft,
      top: blockRect.top - br.top + body.scrollTop
    };
  }

  function ensureLayer(body) {
    var host = body.querySelector('#pd-web-anno-overlay') || body;
    var layer = host.querySelector('#pd-anno-layer') || body.querySelector('#pd-anno-layer');
    if (!layer) {
      layer = document.createElement('div');
      layer.id = 'pd-anno-layer';
      layer.className = 'pd-anno-layer';
      host.appendChild(layer);
    } else if (layer.parentElement !== host) {
      host.appendChild(layer);
    }
    layer.style.height = body.classList.contains('pd-doc-web-body')
      ? Math.max(body.clientHeight, 1) + 'px'
      : Math.max(body.scrollHeight, body.clientHeight) + 'px';
    return layer;
  }

  function requestWebLocations(view) {
    var body = document.getElementById('doc-preview-body');
    var frame = document.getElementById('pd-browser-iframe');
    if (!body || !body.classList.contains('pd-doc-web-body') || !frame || !frame.contentWindow || !view) { return; }
    var state = annoCache[docKey(view)];
    var items = (state && state.items) || [];
    webBridge.seq += 1;
    try {
      frame.contentWindow.postMessage({
        type: 'pd-web-locate',
        seq: webBridge.seq,
        items: items.map(function (it) { return { id: it.id, anchorText: it.anchorText || '' }; })
      }, '*');
    } catch (_) {}
  }

  function buildAnnoCardHtml(item, stage) {
    var busy = !!annoBusy[item.id];
    var fus = Array.isArray(item.followUps) ? item.followUps : [];
    var fuHtml = '';
    if (stage >= 2 && fus.length) {
      fuHtml = '<div class="pd-anno-fu-wrap"><div class="pd-anno-fu-label">' + esc(pdT('可能追问（点击后生成）：')) + '</div>' +
        '<div class="pd-anno-fu-chips">' + fus.map(function (fu, idx) {
          var loading = !!annoBusy[item.id + ':fu:' + idx];
          var hasAns = !!(fu && fu.answer);
          return '<button type="button" class="pd-anno-fu-chip' + (hasAns ? ' done' : '') + '" data-anno-fu="' + esc(item.id) + '" data-fu-idx="' + idx + '"' + (loading ? ' disabled' : '') + '>' +
            icon(loading ? 'loader' : (hasAns ? 'check' : 'sparkles'), 12) +
            '<span>' + esc((fu && fu.question) || '') + '</span></button>';
        }).join('') + '</div>' +
        fus.map(function (fu, idx) {
          if (!fu || !fu.answer) { return ''; }
          return '<div class="pd-anno-fu-ans"><div class="pd-anno-fu-q">' + esc(fu.question) + '</div><div class="pd-anno-fu-a">' + ctx.md(fu.answer) + '</div></div>';
        }).join('') + '</div>';
    }
    var ansHtml = '';
    if (stage >= 2) {
      ansHtml = '<div class="pd-anno-ans-wrap">' +
        (busy && !item.answer
          ? '<div class="pd-anno-loading"><span class="pd-typing"><i></i><i></i><i></i></span><span>' + esc(pdT('正在提炼简短解答…')) + '</span></div>'
          : '<div class="pd-anno-ans pd-md">' + ctx.md(item.answer || '') + '</div>' + fuHtml) +
        '</div>';
    }
    return '<div class="pd-anno-card-head">' +
      '<span class="pd-anno-badge">' + icon('sparkles', 12) + '<span>' + esc(pdT('你可能想问')) + '</span></span>' +
      '<button type="button" class="pd-icon-btn pd-anno-close" data-anno-close="' + esc(item.id) + '" title="' + esc(pdT('收起')) + '" aria-label="' + esc(pdT('收起')) + '">' + icon('x', 13) + '</button>' +
      '</div>' +
      '<button type="button" class="pd-anno-q-btn" data-anno-dot="' + esc(item.id) + '">' +
      '<span class="pd-anno-q-txt">' + esc(item.question || '') + '</span>' +
      (stage === 1 ? '<span class="pd-anno-tip">' + esc(pdT('再次点击查看解答')) + '</span>' : '') +
      '</button>' + ansHtml;
  }

  function renderAnnotations(view) {
    var body = document.getElementById('doc-preview-body');
    if (!body || !view || !ctx.documentActive(view)) { return; }
    clearAnnotationDOM();
    if (!dotsVisible) {
      if (readState.open) { syncReadingPop(view); }
      return;
    }
    var state = annoCache[docKey(view)];
    var items = (state && state.items) || [];
    if (!items.length) { return; }
    var layer = ensureLayer(body);
    items.forEach(function (item) {
      var pos = locateAnchor(body, item.anchorText, item.id);
      if (!pos) { return; }
      var stage = annoOpenState[item.id] || 0;
      var dot = document.createElement('button');
      dot.type = 'button';
      dot.className = 'pd-anno-dot' + (stage > 0 ? ' open' : '') + (item.answer ? ' answered' : '') + (readState.id === item.id && readState.open ? ' active' : '');
      dot.dataset.annoDot = item.id;
      if (pos.left > Math.max(240, body.clientWidth - 520)) { dot.classList.add('tip-left'); }
      dot.style.left = Math.round(pos.left) + 'px';
      dot.style.top = Math.round(pos.top) + 'px';
      dot.title = pdT('你可能想问：') + (item.question || '');
      dot.setAttribute('aria-label', pdT('查看 AI 增强阅读：') + (item.question || ''));
      dot.innerHTML = '<span class="pd-anno-dot-core"></span><span class="pd-anno-dot-ring"></span>' +
        '<span class="pd-anno-hover" role="tooltip"><span class="pd-anno-hover-k">' + esc(pdT('你可能想问')) + '</span><span class="pd-anno-hover-q">' + esc(item.question || '') + '</span></span>';
      layer.appendChild(dot);
    });
    if (readState.open) { syncReadingPop(view); }
  }

  function upsertAnnoItem(view, updated) {
    if (!view || !updated) { return; }
    var k = docKey(view);
    if (!annoCache[k]) { annoCache[k] = { scanned: true, items: [] }; }
    var list = annoCache[k].items;
    var found = false;
    for (var i = 0; i < list.length; i++) {
      if (list[i].id === updated.id || (updated.scopeKey && list[i].scopeKey === updated.scopeKey)) {
        list[i] = updated;
        found = true;
        break;
      }
    }
    if (!found) { list.push(updated); }
  }

  function syncReadFabBusy(view) {
    var btn = document.getElementById('pd-float-read-btn');
    if (!btn || !view) { return; }
    var k = docKey(view);
    var busy = !!(annoBusy[k + ':extract'] || annoBusy[k + ':vis'] || annoBusy[k + ':ctx']);
    btn.classList.toggle('busy', busy);
    var ic = btn.querySelector('.pd-fab-ico');
    if (ic) { ic.innerHTML = icon(busy ? 'loader' : 'book-marked', 18); }
  }

  function stripSourceForWindows(file, raw) {
    var text = String(raw || '').replace(/\r\n?/g, '\n');
    if (/\.(html?|xhtml|shtml)$/i.test(String(file || ''))) {
      text = text
        .replace(/<!--[\s\S]*?-->/g, '\n')
        .replace(/<(script|style|noscript|template)[^>]*>[\s\S]*?<\/\1>/gi, '\n')
        .replace(/<[^>]+>/g, ' ')
        .replace(/&nbsp;/gi, ' ')
        .replace(/\s+/g, ' ')
        .trim();
    }
    return text.trim();
  }

  function currentScrollRatio(body) {
    if (!body) { return 0; }
    if (body.classList.contains('pd-doc-web-body')) {
      var wMax = Math.max(0, (webBridge.scrollHeight || 0) - (webBridge.clientHeight || 0));
      return wMax > 0 ? Math.max(0, Math.min(1, (webBridge.scrollTop || 0) / wMax)) : 0;
    }
    var max = Math.max(0, body.scrollHeight - body.clientHeight);
    return max > 0 ? Math.max(0, Math.min(1, body.scrollTop / max)) : 0;
  }

  function collectVisibleWindows(view, body) {
    if (!view || !body) { return []; }
    var raw = stripSourceForWindows(view.file, view.sourceText || '');
    if (!raw && !body.classList.contains('pd-doc-web-body')) {
      raw = String(body.innerText || body.textContent || '').trim();
    }
    if (!raw) { return []; }
    var chunkSize = 1400;
    var chunks = [];
    for (var pos = 0; pos < raw.length; pos += chunkSize) {
      var slice = raw.slice(pos, pos + chunkSize).trim();
      if (slice) { chunks.push(slice); }
    }
    if (!chunks.length) { return []; }
    var ratio = currentScrollRatio(body);
    var center = Math.max(0, Math.min(chunks.length - 1, Math.floor(ratio * chunks.length)));
    var k = docKey(view);
    var existing = (annoCache[k] && annoCache[k].items) || [];
    var anchors = existing.map(function (it) { return normText(it.anchorText); }).filter(function (a) { return a.length >= 2; });
    function chunkHasAnno(c) {
      var nc = normText(c);
      for (var i = 0; i < anchors.length; i++) {
        if (nc.indexOf(anchors[i]) >= 0) { return true; }
      }
      return false;
    }
    var start = Math.max(0, center - 1);
    while (start + 5 < chunks.length && chunkHasAnno(chunks[start])) {
      start++;
    }
    if (start > chunks.length - 5) { start = Math.max(0, chunks.length - 5); }
    var picked = [];
    for (var idx = start; idx < chunks.length && picked.length < 5; idx++) {
      if (!chunkHasAnno(chunks[idx])) { picked.push(chunks[idx]); }
    }
    if (!picked.length && !existing.length) {
      return chunks.slice(start, Math.min(chunks.length, start + 5));
    }
    return picked;
  }

  function viewportAlreadyAnnotated(view, body) {
    if (!view || !body) { return true; }
    var k = docKey(view);
    var items = (annoCache[k] && annoCache[k].items) || [];
    if (!items.length) { return false; }
    if (body.classList.contains('pd-doc-web-body')) {
      for (var i = 0; i < items.length; i++) {
        if (locateWebAnchor(body, items[i].id)) { return true; }
      }
      return false;
    }
    var top = body.scrollTop || 0;
    var bottom = top + (body.clientHeight || 600);
    for (var j = 0; j < items.length; j++) {
      var p = locateAnchor(body, items[j].anchorText, items[j].id);
      if (p && p.top >= top - 160 && p.top <= bottom + 160) { return true; }
    }
    return false;
  }

  A.areDotsVisible = function () { return dotsVisible; };

  A.toggleDots = function (view) {
    dotsVisible = !dotsVisible;
    if (ctx) { ctx.save('pd.annoDotsVisible', dotsVisible); }
    if (!dotsVisible) { clearTimeout(autoVisTimer); }
    closeReadQuickMenu();
    if (view && ctx && ctx.documentActive(view)) {
      renderAnnotations(view);
      if (dotsVisible) { requestWebLocations(view); }
    }
    if (ctx) { ctx.toast(pdT(dotsVisible ? '已显示光点' : '已隐藏光点')); }
  };

  function scheduleAutoVisible(view) {
    clearTimeout(autoVisTimer);
    if (!view || !ctx || !ctx.documentActive(view) || !A.isAutoAnnoEnabled() || !dotsVisible) { return; }
    autoVisTimer = setTimeout(function () {
      if (!view || !ctx || !ctx.documentActive(view) || !A.isAutoAnnoEnabled() || !dotsVisible) { return; }
      var body = document.getElementById('doc-preview-body');
      if (!body || viewportAlreadyAnnotated(view, body)) { return; }
      A.extractVisibleAnnotations(view, { silent: true });
    }, 650);
  }

  A.extractVisibleAnnotations = function (view, opts) {
    opts = opts || {};
    if (!view || !ctx.documentActive(view) || ctx.isImage(view.file) || !view.ws || view.ws === 'phone') { return; }
    var body = document.getElementById('doc-preview-body');
    var k = docKey(view);
    var base = ctx.documentBase(view.ws);
    var q = ctx.documentQuery(view.file);
    if (annoBusy[k + ':vis'] || annoBusy[k + ':extract']) {
      if (!opts.silent) { ctx.toast(pdT('正在生成 AI 增强阅读，请勿重复点击')); }
      return;
    }
    var windows = collectVisibleWindows(view, body);
    if (!windows.length) {
      if (opts.initial && !(annoCache[k] && annoCache[k].scanned)) {
        A.extractAnnotations(view, false);
        return;
      }
      if (!opts.silent) {
        ctx.toast(pdT(annoCache[k] && annoCache[k].items && annoCache[k].items.length ? '当前可见范围已增强，滚动到新区域后可继续增强' : '当前可见范围没有可增强的文本'));
      }
      return;
    }
    annoBusy[k + ':vis'] = true;
    syncReadFabBusy(view);
    if (!opts.silent) { ctx.toast(pdT('正在增强可见范围…')); }
    if (readState.open) { syncReadingPop(view); }
    ctx.api('POST', base + '/document-annotations/extract' + q, { mode: 'visible', windows: windows }).then(function (ex) {
      markDocSig(view);
      annoCache[k] = {
        contentHash: ex.contentHash || '',
        scanned: !!ex.scanned || (Array.isArray(ex.items) && ex.items.length > 0),
        chatId: ex.chatId || '',
        items: Array.isArray(ex.items) ? ex.items : []
      };
      if (ctx.documentActive(view)) {
        renderAnnotations(view);
        requestWebLocations(view);
        if (readState.open) { syncReadingPop(view); }
      }
    }).catch(function (er) {
      if (!opts.silent) { ctx.toast((er && er.message) || pdT('生成 AI 增强阅读失败')); }
    }).finally(function () {
      delete annoBusy[k + ':vis'];
      syncReadFabBusy(view);
      if (ctx.documentActive(view) && readState.open) { syncReadingPop(view); }
    });
  };

  A.syncAnnotations = function (view, allowExtract, opts) {
    if (!view || !ctx.documentActive(view) || ctx.isImage(view.file) || !view.ws || view.ws === 'phone') { return; }
    opts = opts || {};
    var k = docKey(view);
    var base = ctx.documentBase(view.ws);
    var q = ctx.documentQuery(view.file);
    var cached = annoCache[k];
    var stale = isStale(view);
    if (cached && cached.scanned && !opts.force && !(stale && allowExtract)) {
      renderAnnotations(view);
      requestWebLocations(view);
      return;
    }
    if (annoBusy[k + ':load']) { return; }
    annoBusy[k + ':load'] = true;
    ctx.api('GET', base + '/document-annotations' + q).then(function (res) {
      annoCache[k] = {
        contentHash: res.contentHash || '',
        scanned: !!res.scanned,
        chatId: res.chatId || '',
        items: Array.isArray(res.items) ? res.items : []
      };
      if (ctx.documentActive(view)) {
        renderAnnotations(view);
        requestWebLocations(view);
      }
      var hasItems = annoCache[k].items.length > 0;
      var shouldExtract = allowExtract && ((A.isAutoAnnoEnabled() && (!annoCache[k].scanned || !hasItems || stale)) || !!opts.force);
      if (shouldExtract && !annoBusy[k + ':extract'] && !annoBusy[k + ':vis']) {
        delete annoBusy[k + ':load'];
        if (opts.force) {
          A.extractAnnotations(view, true);
        } else {
          A.extractVisibleAnnotations(view, { initial: true, silent: false });
        }
      }
    }).catch(function () {}).finally(function () {
      delete annoBusy[k + ':load'];
    });
  };

  A.extractAnnotations = function (view, force) {
    if (!view || !ctx.documentActive(view) || ctx.isImage(view.file) || !view.ws || view.ws === 'phone') { return; }
    var k = docKey(view);
    var base = ctx.documentBase(view.ws);
    var q = ctx.documentQuery(view.file);
    if (annoBusy[k + ':extract']) {
      ctx.toast(pdT('正在生成 AI 增强阅读，请勿重复点击'));
      return;
    }
    annoBusy[k + ':extract'] = true;
    syncReadFabBusy(view);
    ctx.toast(pdT('正在生成 AI 增强阅读…'));
    if (readState.open) { syncReadingPop(view); }
    ctx.api('POST', base + '/document-annotations/extract' + q, force ? { force: true } : {}).then(function (ex) {
      if (force || !ex.cached) { markDocSig(view); }
      annoCache[k] = {
        contentHash: ex.contentHash || '',
        scanned: !!ex.scanned || (Array.isArray(ex.items) && ex.items.length > 0),
        chatId: ex.chatId || '',
        items: Array.isArray(ex.items) ? ex.items : []
      };
      if (ctx.documentActive(view)) {
        renderAnnotations(view);
        requestWebLocations(view);
        if (readState.open) { syncReadingPop(view); }
      }
    }).catch(function (er) {
      ctx.toast((er && er.message) || pdT('生成 AI 增强阅读失败'));
    }).finally(function () {
      delete annoBusy[k + ':extract'];
      syncReadFabBusy(view);
      if (ctx.documentActive(view) && readState.open && !readState.id) {
        var state = annoCache[k];
        if (state && state.items && state.items.length) {
          readState.id = state.items[0].id;
          syncReadingPop(view);
        }
      }
    });
  };

  function openReadingWindow(view, id) {
    readState.open = true;
    if (id) { readState.id = id; }
    var state = annoCache[docKey(view)];
    if (!readState.id && state && state.items && state.items.length) { readState.id = state.items[0].id; }
    var btn = document.getElementById('pd-float-read-btn');
    if (btn && btn._pdDockRefresh) { btn._pdDockRefresh(); }
    syncReadingPop(view);
    renderAnnotations(view);
    if (isStale(view) && state && state.scanned && view && ctx.documentActive(view)) {
      A.extractAnnotations(view, true);
    }
  }

  A.openReadingWindow = openReadingWindow;

  A.closeReadingWindow = function () {
    readState.open = false;
    readState.id = '';
    var pop = document.getElementById('pd-float-read-pop');
    if (pop) { pop.remove(); }
    var btn = document.getElementById('pd-float-read-btn');
    if (btn) {
      btn.classList.remove('active');
      if (btn._pdDockRefresh) { btn._pdDockRefresh(); }
    }
  };

  function handleDotClick(view, id) {
    if (!view || !id) { return; }
    var state = annoCache[docKey(view)];
    var item = state && state.items.filter(function (x) { return x.id === id; })[0];
    if (!item) { return; }
    readState.open = true;
    readState.id = id;
    var curStage = annoOpenState[id] || 0;
    if (curStage === 0) {
      annoOpenState[id] = item.answer ? 2 : 1;
      var btn0 = document.getElementById('pd-float-read-btn');
      if (btn0 && btn0._pdDockRefresh) { btn0._pdDockRefresh(); }
      renderAnnotations(view);
      syncReadingPop(view);
      return;
    }
    if (curStage === 1) {
      annoOpenState[id] = 2;
      renderAnnotations(view);
      syncReadingPop(view);
      if (!item.answer && !annoBusy[id]) {
        annoBusy[id] = true;
        syncReadingPop(view);
        ctx.api('POST', ctx.documentBase(view.ws) + '/document-annotations/answer' + ctx.documentQuery(view.file), { id: id })
          .then(function (updated) {
            upsertAnnoItem(view, updated);
            if (updated.chatId) { view.loaded = false; }
          })
          .catch(function (er) {
            annoOpenState[id] = 1;
            ctx.toast((er && er.message) || pdT('生成解读失败'));
          })
          .finally(function () {
            delete annoBusy[id];
            if (ctx.documentActive(view)) {
              renderAnnotations(view);
              syncReadingPop(view);
            }
          });
      }
      return;
    }
    annoOpenState[id] = 0;
    renderAnnotations(view);
    syncReadingPop(view);
  }

  function handleFollowUpClick(view, id, idx) {
    if (!view || !id) { return; }
    var busyKey = id + ':fu:' + idx;
    if (annoBusy[busyKey]) { return; }
    annoBusy[busyKey] = true;
    syncReadingPop(view);
    ctx.api('POST', ctx.documentBase(view.ws) + '/document-annotations/followup' + ctx.documentQuery(view.file), { id: id, index: idx })
      .then(function (updated) {
        upsertAnnoItem(view, updated);
        if (updated.chatId) { view.loaded = false; }
      })
      .catch(function (er) { ctx.toast((er && er.message) || pdT('生成追问失败')); })
      .finally(function () {
        delete annoBusy[busyKey];
        if (ctx.documentActive(view)) {
          renderAnnotations(view);
          syncReadingPop(view);
        }
      });
  }

  function askCustomQuestion(view, id, question) {
    var q = String(question || '').trim();
    if (!view || !id || !q) { return; }
    var state = annoCache[docKey(view)];
    var item = state && (state.items || []).filter(function (x) { return x.id === id; })[0];
    var idx = item && Array.isArray(item.followUps) ? item.followUps.length : 0;
    var busyKey = id + ':fu:new';
    if (annoBusy[busyKey]) { return; }
    annoBusy[busyKey] = true;
    syncReadingPop(view);
    ctx.api('POST', ctx.documentBase(view.ws) + '/document-annotations/followup' + ctx.documentQuery(view.file), { id: id, index: idx, question: q })
      .then(function (updated) {
        upsertAnnoItem(view, updated);
        if (updated && updated.chatId) { view.loaded = false; }
      })
      .catch(function (er) { ctx.toast((er && er.message) || pdT('生成追问失败')); })
      .finally(function () {
        delete annoBusy[busyKey];
        if (ctx.documentActive(view)) {
          renderAnnotations(view);
          syncReadingPop(view);
        }
      });
  }

  A.triggerContextExplain = function (view, anchorText, before, after) {
    if (!view || !anchorText) { return; }
    var k = docKey(view);
    var existing = (annoCache[k] && annoCache[k].items || []).filter(function (x) {
      return normText(x.anchorText) === normText(anchorText) && x.answer;
    })[0];
    if (existing) {
      annoOpenState[existing.id] = 2;
      openReadingWindow(view, existing.id);
      renderAnnotations(view);
      return;
    }
    if (annoBusy[k + ':ctx']) {
      openReadingWindow(view);
      return;
    }
    annoBusy[k + ':ctx'] = true;
    pendingCtx = { anchorText: anchorText };
    syncReadFabBusy(view);
    openReadingWindow(view);
    ctx.api('POST', ctx.documentBase(view.ws) + '/document-annotations/context' + ctx.documentQuery(view.file), {
      anchorText: anchorText,
      contextBefore: before || '',
      contextAfter: after || ''
    }).then(function (item) {
      pendingCtx = null;
      upsertAnnoItem(view, item);
      annoOpenState[item.id] = 2;
      if (item.chatId) { view.loaded = false; }
      if (ctx.documentActive(view)) {
        openReadingWindow(view, item.id);
        renderAnnotations(view);
        requestWebLocations(view);
      }
    }).catch(function (er) {
      pendingCtx = null;
      ctx.toast((er && er.message) || pdT('解读失败'));
    }).finally(function () {
      pendingCtx = null;
      delete annoBusy[k + ':ctx'];
      syncReadFabBusy(view);
      if (ctx.documentActive(view) && readState.open) { syncReadingPop(view); }
    });
  };

  /* ---------- 悬浮边缘自动隐藏按钮公共拖拽逻辑 ---------- */
  function makeEdgeDraggable(btn, opts) {
    if (!btn || btn.dataset.edgeBound) { return; }
    btn.dataset.edgeBound = '1';
    var side = opts.defaultSide;
    var saved = ctx.load(opts.prefKey, null);
    if (saved && typeof saved === 'object') {
      if (saved.side === 'left' || saved.side === 'right') { side = saved.side; }
      if (typeof saved.topPct === 'number') { btn.dataset.topPct = String(saved.topPct); }
    }

    function stageRect() {
      var stage = btn.closest('.pd-doc-stage');
      return stage ? stage.getBoundingClientRect() : { left: 0, top: 0, width: window.innerWidth, height: window.innerHeight };
    }

    function applyDock() {
      var sr = stageRect();
      var pct = parseFloat(btn.dataset.topPct || opts.defaultTopPct);
      var h = btn.offsetHeight || 42;
      var maxTop = Math.max(12, sr.height - h - 12);
      var top = Math.max(12, Math.min(maxTop, sr.height * pct));
      btn.style.top = Math.round(top) + 'px';
      btn.style.bottom = 'auto';
      btn.dataset.side = side;
      if (side === 'left') {
        btn.style.left = '8px';
        btn.style.right = 'auto';
      } else {
        btn.style.right = '8px';
        btn.style.left = 'auto';
      }
    }

    function scheduleHide() {
      clearTimeout(hideTimers[opts.prefKey]);
      if (opts.isOpen && opts.isOpen()) {
        btn.classList.remove('pd-edge-hidden');
        return;
      }
      hideTimers[opts.prefKey] = setTimeout(function () {
        if (!btn.matches(':hover') && !(opts.isOpen && opts.isOpen())) {
          btn.classList.add('pd-edge-hidden');
        }
      }, 2200);
    }

    btn.addEventListener('mouseenter', function () {
      clearTimeout(hideTimers[opts.prefKey]);
      btn.classList.remove('pd-edge-hidden');
    });
    btn.addEventListener('mouseleave', scheduleHide);

    btn.addEventListener('pointerdown', function (e) {
      if (e.button !== 0) { return; }
      e.preventDefault();
      clearTimeout(hideTimers[opts.prefKey]);
      btn.classList.remove('pd-edge-hidden');
      var sr = stageRect();
      var br = btn.getBoundingClientRect();
      var startX = e.clientX, startY = e.clientY;
      var offX = startX - br.left, offY = startY - br.top;
      var moved = false;
      btn.classList.add('dragging');

      function onMove(ev) {
        if (Math.abs(ev.clientX - startX) > 5 || Math.abs(ev.clientY - startY) > 5) {
          moved = true;
        }
        if (!moved) { return; }
        var bw = btn.offsetWidth || 42, bh = btn.offsetHeight || 42;
        var left = Math.max(6, Math.min(sr.width - bw - 6, ev.clientX - sr.left - offX));
        var top = Math.max(10, Math.min(sr.height - bh - 10, ev.clientY - sr.top - offY));
        btn.style.left = Math.round(left) + 'px';
        btn.style.right = 'auto';
        btn.style.top = Math.round(top) + 'px';
      }
      function onUp(ev) {
        document.removeEventListener('pointermove', onMove);
        document.removeEventListener('pointerup', onUp);
        document.removeEventListener('pointercancel', onUp);
        btn.classList.remove('dragging');
        if (moved) {
          var brEnd = btn.getBoundingClientRect();
          var centerX = brEnd.left - sr.left + brEnd.width / 2;
          side = centerX < sr.width / 2 ? 'left' : 'right';
          var pct = Math.max(0.06, Math.min(0.88, (brEnd.top - sr.top) / Math.max(1, sr.height)));
          btn.dataset.topPct = String(pct);
          applyDock();
          ctx.save(opts.prefKey, { side: side, topPct: pct });
          scheduleHide();
        } else {
          opts.onClick();
        }
      }
      document.addEventListener('pointermove', onMove);
      document.addEventListener('pointerup', onUp);
      document.addEventListener('pointercancel', onUp);
    });

    applyDock();
    scheduleHide();
    btn._pdDockRefresh = function () { applyDock(); scheduleHide(); };
  }

  function stagePopPosition(pop, btn, stage, popW, popH) {
    var sr = stage.getBoundingClientRect();
    var br = btn.getBoundingClientRect();
    var side = btn.dataset.side || 'right';
    var left = side === 'right'
      ? br.left - sr.left - popW - 10
      : br.right - sr.left + 10;
    left = Math.max(10, Math.min(sr.width - popW - 10, left));
    var actualH = Math.min(popH, pop.offsetHeight || popH);
    var top = Math.max(10, Math.min(sr.height - actualH - 10, br.top - sr.top - actualH * 0.45));
    pop.style.left = Math.round(left) + 'px';
    pop.style.top = Math.round(top) + 'px';
  }

  /* ---------- 右侧悬浮大纲目录 ---------- */
  function renderFloatOutline(view) {
    var stage = document.querySelector('.pd-doc-stage');
    if (!stage || !view || ctx.isImage(view.file)) { return; }
    var btn = document.getElementById('pd-float-outline-btn');
    if (!btn) {
      btn = document.createElement('button');
      btn.type = 'button';
      btn.id = 'pd-float-outline-btn';
      btn.className = 'pd-float-fab pd-float-outline-btn';
      btn.title = pdT('大纲目录');
      btn.setAttribute('aria-label', pdT('大纲目录'));
      btn.innerHTML = icon('list-tree', 18);
      stage.appendChild(btn);
    }
    var hasToc = !!(view.toc && view.toc.length);
    btn.hidden = !hasToc;
    if (!hasToc) {
      floatOutlineOpen = false;
      var oldPop = document.getElementById('pd-float-outline-pop');
      if (oldPop) { oldPop.remove(); }
      return;
    }
    makeEdgeDraggable(btn, {
      prefKey: 'pd.floatOutlinePos',
      defaultSide: 'right',
      defaultTopPct: 0.72,
      isOpen: function () { return floatOutlineOpen; },
      onClick: function () {
        floatOutlineOpen = !floatOutlineOpen;
        syncFloatOutlinePop(view);
        if (btn._pdDockRefresh) { btn._pdDockRefresh(); }
      }
    });
    syncFloatOutlinePop(view);
  }

  function syncFloatOutlinePop(view) {
    var stage = document.querySelector('.pd-doc-stage');
    var btn = document.getElementById('pd-float-outline-btn');
    if (!stage || !btn) { return; }
    var pop = document.getElementById('pd-float-outline-pop');
    btn.classList.toggle('active', floatOutlineOpen);
    if (!floatOutlineOpen || !view || !view.toc || !view.toc.length) {
      if (pop) { pop.remove(); }
      return;
    }
    if (!pop) {
      pop = document.createElement('div');
      pop.id = 'pd-float-outline-pop';
      pop.className = 'pd-float-outline-pop';
      stage.appendChild(pop);
    }
    var activeIdx = ctx.docCurrentHeadingIndex(view, document.getElementById('doc-preview-body'));
    pop.innerHTML = '<div class="pd-float-outline-head"><span>' + esc(pdT('大纲目录')) + '</span><span class="pd-muted">' +
      view.toc.length + pdT(' 节') + '</span><button type="button" class="pd-icon-btn" data-float-outline-close="1" aria-label="' + esc(pdT('关闭')) + '">' + icon('x', 14) + '</button></div>' +
      '<div class="pd-float-outline-list">' + ctx.docOutlineItemsHtml(view, activeIdx) + '</div>';
    var sr = stage.getBoundingClientRect();
    var popW = Math.min(272, Math.max(200, sr.width - 28));
    var popH = Math.min(380, Math.max(180, sr.height - 28));
    pop.style.width = popW + 'px';
    pop.style.maxHeight = popH + 'px';
    stagePopPosition(pop, btn, stage, popW, popH);
  }

  /* ---------- 左侧悬浮最高层级标题导航 ---------- */
  function topLevelToc(view) {
    if (!view || !view.toc || !view.toc.length) { return []; }
    var min = view.toc.reduce(function (m, h) { return Math.min(m, h.level); }, 6);
    return view.toc.map(function (h, i) { return { h: h, i: i }; }).filter(function (x) { return x.h.level === min; });
  }

  function renderFloatTopLevel(view) {
    var stage = document.querySelector('.pd-doc-stage');
    if (!stage || !view || ctx.isImage(view.file)) { return; }
    var btn = document.getElementById('pd-float-toplevel-btn');
    if (!btn) {
      btn = document.createElement('button');
      btn.type = 'button';
      btn.id = 'pd-float-toplevel-btn';
      btn.className = 'pd-float-fab pd-float-toplevel-btn';
      btn.title = pdT('顶级标题');
      btn.setAttribute('aria-label', pdT('顶级标题'));
      btn.innerHTML = icon('text-align-start', 18);
      stage.appendChild(btn);
    }
    var tops = topLevelToc(view);
    btn.hidden = !tops.length;
    if (!tops.length) {
      topLevelOpen = false;
      var oldPop = document.getElementById('pd-float-toplevel-pop');
      if (oldPop) { oldPop.remove(); }
      return;
    }
    makeEdgeDraggable(btn, {
      prefKey: 'pd.floatTopLevelPos',
      defaultSide: 'left',
      defaultTopPct: 0.86,
      isOpen: function () { return topLevelOpen; },
      onClick: function () {
        topLevelOpen = !topLevelOpen;
        syncFloatTopLevelPop(view);
        if (btn._pdDockRefresh) { btn._pdDockRefresh(); }
      }
    });
    syncFloatTopLevelPop(view);
  }

  function syncFloatTopLevelPop(view) {
    var stage = document.querySelector('.pd-doc-stage');
    var btn = document.getElementById('pd-float-toplevel-btn');
    if (!stage || !btn) { return; }
    var pop = document.getElementById('pd-float-toplevel-pop');
    btn.classList.toggle('active', topLevelOpen);
    var tops = topLevelToc(view);
    if (!topLevelOpen || !tops.length) {
      if (pop) { pop.remove(); }
      return;
    }
    if (!pop) {
      pop = document.createElement('div');
      pop.id = 'pd-float-toplevel-pop';
      pop.className = 'pd-float-outline-pop pd-float-toplevel-pop';
      stage.appendChild(pop);
    }
    var cur = ctx.docCurrentHeadingIndex(view, document.getElementById('doc-preview-body'));
    pop.innerHTML = '<div class="pd-float-outline-head"><span>' + esc(pdT('顶级标题')) + '</span><span class="pd-muted">' +
      tops.length + pdT(' 节') + '</span><button type="button" class="pd-icon-btn" data-toplevel-close="1" aria-label="' + esc(pdT('关闭')) + '">' + icon('x', 14) + '</button></div>' +
      '<div class="pd-float-outline-list">' + tops.map(function (x) {
        return '<button type="button" class="pd-doc-toc-item top' + (x.i === cur ? ' active' : '') + '" data-toplevel-jump="' + x.i + '">' + esc(x.h.text) + '</button>';
      }).join('') + '</div>';
    var sr = stage.getBoundingClientRect();
    var popW = Math.min(272, Math.max(200, sr.width - 28));
    var popH = Math.min(380, Math.max(180, sr.height - 28));
    pop.style.width = popW + 'px';
    pop.style.maxHeight = popH + 'px';
    stagePopPosition(pop, btn, stage, popW, popH);
  }

  /* ---------- AI 增强阅读悬浮窗口（聚合查看 + 上一个/下一个） ---------- */

  function orderedItems(view) {
    var state = annoCache[docKey(view)];
    var items = (state && state.items) || [];
    var body = document.getElementById('doc-preview-body');
    if (!body) { return items.slice(); }
    var itemsWithPos = items.map(function (item, idx) {
      var pos = locateAnchor(body, item.anchorText, item.id);
      return { item: item, idx: idx, top: pos ? pos.top : Number.MAX_SAFE_INTEGER, left: pos ? pos.left : 0 };
    });
    itemsWithPos.sort(function (a, b) { return (a.top - b.top) || (a.left - b.left) || (a.idx - b.idx); });
    return itemsWithPos.map(function (x) { return x.item; });
  }

  function scrollToAnno(view, item) {
    var body = document.getElementById('doc-preview-body');
    if (!body || !item) { return; }
    if (body.classList.contains('pd-doc-web-body')) {
      var frame = document.getElementById('pd-browser-iframe');
      if (frame && frame.contentWindow) {
        try { frame.contentWindow.postMessage({ type: 'pd-web-jump-anchor', anchorText: item.anchorText || '' }, '*'); } catch (_) {}
      }
      return;
    }
    var pos = locateAnchor(body, item.anchorText, item.id);
    if (!pos) { return; }
    body.scrollTo({ top: Math.max(0, pos.top - body.clientHeight * 0.28), behavior: 'smooth' });
  }

  function renderReadingButton(view) {
    var stage = document.querySelector('.pd-doc-stage');
    if (!stage || !view || ctx.isImage(view.file) || !view.ws || view.ws === 'phone') { return; }
    var btn = document.getElementById('pd-float-read-btn');
    if (!btn) {
      btn = document.createElement('button');
      btn.type = 'button';
      btn.id = 'pd-float-read-btn';
      btn.className = 'pd-float-fab pd-float-read-btn';
      btn.title = pdT('AI 增强阅读');
      btn.setAttribute('aria-label', pdT('AI 增强阅读'));
      btn.innerHTML = '<span class="pd-fab-ico">' + icon('book-marked', 18) + '</span>';
      stage.appendChild(btn);
    }
    makeEdgeDraggable(btn, {
      prefKey: 'pd.floatReadPos',
      defaultSide: 'right',
      defaultTopPct: 0.34,
      isOpen: function () { return readState.open || quickMenuOpen; },
      onClick: function () {
        quickMenuOpen = !quickMenuOpen;
        if (quickMenuOpen) {
          floatOutlineOpen = false;
          topLevelOpen = false;
          syncFloatOutlinePop(view);
          syncFloatTopLevelPop(view);
        }
        syncReadQuickMenu(view);
        if (btn._pdDockRefresh) { btn._pdDockRefresh(); }
      }
    });
    syncReadFabBusy(view);
    btn.classList.toggle('active', readState.open || quickMenuOpen);
    if (quickMenuOpen) { syncReadQuickMenu(view); }
    if (readState.open) { syncReadingPop(view); }
  }

  function closeReadQuickMenu() {
    quickMenuOpen = false;
    var qm = document.getElementById('pd-read-quick-menu');
    if (qm) { qm.remove(); }
    var btn = document.getElementById('pd-float-read-btn');
    if (btn) {
      btn.classList.toggle('active', readState.open);
      if (btn._pdDockRefresh) { btn._pdDockRefresh(); }
    }
  }

  function syncReadQuickMenu(view) {
    var stage = document.querySelector('.pd-doc-stage');
    var btn = document.getElementById('pd-float-read-btn');
    if (!stage || !btn) { return; }
    var qm = document.getElementById('pd-read-quick-menu');
    btn.classList.toggle('active', readState.open || quickMenuOpen);
    if (!quickMenuOpen || !view || !ctx.documentActive(view)) {
      if (qm) { qm.remove(); }
      return;
    }
    if (!qm) {
      qm = document.createElement('div');
      qm.id = 'pd-read-quick-menu';
      qm.className = 'pd-float-outline-pop pd-read-quick-menu';
      stage.appendChild(qm);
    }
    qm.innerHTML =
      '<button type="button" class="pd-read-quick-item" data-read-quick-act="toggle-dots">' +
        icon(dotsVisible ? 'eye-off' : 'eye', 15) + '<span>' + esc(pdT(dotsVisible ? '隐藏光点' : '显示光点')) + '</span></button>' +
      '<button type="button" class="pd-read-quick-item" data-read-quick-act="extract-visible">' +
        icon('sparkles', 15) + '<span>' + esc(pdT('增强附近内容')) + '</span></button>' +
      '<button type="button" class="pd-read-quick-item" data-read-quick-act="open-panel">' +
        icon('book-marked', 15) + '<span>' + esc(pdT('AI 增强阅读')) + '</span></button>' +
      '<button type="button" class="pd-read-quick-item" data-go="' + esc(ctx.documentURL(view.ws, view.file) + '?anno') + '">' +
        icon('list-checks', 15) + '<span>' + esc(pdT('查看全部批注')) + '</span></button>';
    var sr = stage.getBoundingClientRect();
    var popW = Math.min(200, Math.max(168, sr.width - 28));
    var popH = qm.offsetHeight || 168;
    qm.style.width = popW + 'px';
    stagePopPosition(qm, btn, stage, popW, popH);
  }

  function syncReadingPop(view) {
    var stage = document.querySelector('.pd-doc-stage');
    var btn = document.getElementById('pd-float-read-btn');
    if (!stage || !btn) { return; }
    var pop = document.getElementById('pd-float-read-pop');
    btn.classList.toggle('active', readState.open);
    if (!readState.open || !view || !ctx.documentActive(view)) {
      if (pop) { pop.remove(); }
      return;
    }
    var k = docKey(view);
    var items = orderedItems(view);
    if (!readState.id && items.length) { readState.id = items[0].id; }
    var activeIdx = -1;
    for (var i = 0; i < items.length; i++) {
      if (items[i].id === readState.id) { activeIdx = i; break; }
    }
    if (activeIdx < 0 && items.length) { activeIdx = 0; readState.id = items[0].id; }
    var item = activeIdx >= 0 ? items[activeIdx] : null;
    var stageNo = item ? (annoOpenState[item.id] || 0) : 0;
    if (item && stageNo === 0 && item.answer) { stageNo = 2; annoOpenState[item.id] = 2; }
    var cfg = annoCfg();
    var mode = activeMode(cfg);
    var loadingExtract = !!(annoBusy[k + ':extract'] || annoBusy[k + ':vis']);
    var loadingCtx = !!(annoBusy[k + ':ctx'] && pendingCtx);

    if (!pop) {
      pop = document.createElement('div');
      pop.id = 'pd-float-read-pop';
      pop.className = 'pd-float-outline-pop pd-read-pop';
      stage.appendChild(pop);
    }
    var ctxBanner = loadingCtx
      ? '<div class="pd-read-gen-banner"><span class="pd-typing"><i></i><i></i><i></i></span><span>' + esc(pdT('正在解读：') + (pendingCtx.anchorText || '').slice(0, 32)) + '</span></div>'
      : (loadingExtract
          ? '<div class="pd-read-gen-banner"><span class="pd-typing"><i></i><i></i><i></i></span><span>' + esc(pdT('正在生成 AI 增强阅读…')) + '</span></div>'
          : '');
    if (!item) {
      pop.innerHTML = '<div class="pd-read-head"><span class="pd-read-title">' + icon('sparkles', 14) + '<span>' + esc(pdT('AI 增强阅读')) + '</span></span>' +
        '<span class="pd-read-sub">' + esc(mode.name || '') + ' · ' + esc(densityLabel(cfg.density)) + '</span>' +
        '<div class="pd-read-head-acts">' +
        '<button type="button" class="pd-icon-btn" data-go="settings/annotation" title="' + esc(pdT('AI 增强阅读设置')) + '" aria-label="' + esc(pdT('AI 增强阅读设置')) + '">' + icon('settings', 14) + '</button>' +
        '<button type="button" class="pd-icon-btn" data-read-close="1" title="' + esc(pdT('关闭')) + '" aria-label="' + esc(pdT('关闭')) + '">' + icon('x', 14) + '</button>' +
        '</div></div>' + ctxBanner +
        '<div class="pd-read-empty">' + esc(pdT(loadingCtx ? '正在生成 AI 解读…' : (loadingExtract ? '正在生成 AI 增强阅读…' : '这篇文档还没有 AI 增强阅读词条'))) +
        '<div class="pd-read-empty-acts">' +
        '<button type="button" class="pd-btn pd-btn-primary pd-btn-sm" data-read-vis="1"' + (loadingExtract ? ' disabled' : '') + '>' + icon('sparkles', 13) + '<span>' + esc(pdT('增强附近内容')) + '</span></button>' +
        '<button type="button" class="pd-btn pd-btn-sm" data-read-regen="1"' + (loadingExtract ? ' disabled' : '') + '>' + icon('refresh-cw', 13) + '<span>' + esc(pdT('生成 AI 增强阅读')) + '</span></button>' +
        '</div></div>';
    } else {
      var busy = !!annoBusy[item.id];
      var fus = Array.isArray(item.followUps) ? item.followUps : [];
      var ansHtml = '';
      if (stageNo >= 2) {
        if (busy && !item.answer) {
          ansHtml = '<div class="pd-anno-loading"><span class="pd-typing"><i></i><i></i><i></i></span><span>' + esc(pdT('正在提炼简短解答…')) + '</span></div>';
        } else {
          ansHtml = '<div class="pd-anno-ans-wrap"><div class="pd-anno-ans pd-md">' + ctx.md(item.answer || '') + '</div>';
          if (fus.length) {
            ansHtml += '<div class="pd-anno-fu-wrap"><div class="pd-anno-fu-label">' + esc(pdT('可能追问（点击后生成）：')) + '</div>' +
              '<div class="pd-anno-fu-chips">' + fus.map(function (fu, idx) {
                var floading = !!annoBusy[item.id + ':fu:' + idx];
                var hasAns = !!(fu && fu.answer);
                return '<button type="button" class="pd-anno-fu-chip' + (hasAns ? ' done' : '') + '" data-anno-fu="' + esc(item.id) + '" data-fu-idx="' + idx + '"' + (floading ? ' disabled' : '') + '>' +
                  icon(floading ? 'loader' : (hasAns ? 'check' : 'sparkles'), 12) + '<span>' + esc((fu && fu.question) || '') + '</span></button>';
              }).join('') + '</div>' +
              fus.map(function (fu) {
                if (!fu || !fu.answer) { return ''; }
                return '<div class="pd-anno-fu-ans"><div class="pd-anno-fu-q">' + esc(fu.question) + '</div><div class="pd-anno-fu-a">' + ctx.md(fu.answer) + '</div></div>';
              }).join('') + '</div>';
          }
          ansHtml += '</div>';
        }
      }
      pop.innerHTML = '<div class="pd-read-head">' +
        '<span class="pd-read-title">' + icon('sparkles', 14) + '<span>' + esc(pdT('AI 增强阅读')) + '</span></span>' +
        '<span class="pd-read-sub">' + esc(mode.name || '') + ' · ' + esc(densityLabel(cfg.density)) + ' · ' + (activeIdx + 1) + ' / ' + items.length + '</span>' +
        '<div class="pd-read-head-acts">' +
        '<button type="button" class="pd-icon-btn" data-go="' + esc(ctx.documentURL(view.ws, view.file) + '?anno') + '" title="' + esc(pdT('查看全部批注')) + '" aria-label="' + esc(pdT('查看全部批注')) + '">' + icon('list-checks', 14) + '</button>' +
        '<button type="button" class="pd-icon-btn" data-go="settings/annotation" title="' + esc(pdT('AI 增强阅读设置')) + '" aria-label="' + esc(pdT('AI 增强阅读设置')) + '">' + icon('settings', 14) + '</button>' +
        '<button type="button" class="pd-icon-btn" data-read-regen="1" title="' + esc(pdT('重新生成')) + '" aria-label="' + esc(pdT('重新生成')) + '"' + (loadingExtract ? ' disabled' : '') + '>' + icon('refresh-cw', 14) + '</button>' +
        '<button type="button" class="pd-icon-btn" data-read-close="1" title="' + esc(pdT('关闭')) + '" aria-label="' + esc(pdT('关闭')) + '">' + icon('x', 14) + '</button>' +
        '</div></div>' + ctxBanner +
        '<div class="pd-read-detail">' +
        '<div class="pd-read-detail-head"><span class="pd-anno-badge">' + icon('sparkles', 12) + '<span>' + esc(pdT('你可能想问')) + '</span></span>' +
        '<button type="button" class="pd-anno-close" data-read-detail-close="1" title="' + esc(pdT('收起')) + '" aria-label="' + esc(pdT('收起')) + '">' + icon('x', 13) + '</button></div>' +
        '<div class="pd-read-anchor"><span class="pd-read-anchor-k">' + esc(pdT('原文')) + '</span><button type="button" class="pd-read-anchor-v" data-read-jump="' + esc(item.id) + '">' + esc(item.anchorText || '') + '</button></div>' +
        '<button type="button" class="pd-anno-q-btn" data-anno-dot="' + esc(item.id) + '">' +
        '<span class="pd-anno-q-txt">' + esc(item.question || '') + '</span>' +
        (stageNo === 1 ? '<span class="pd-anno-tip">' + esc(pdT('再次点击查看解答')) + '</span>' : '') +
        (stageNo === 0 ? '<span class="pd-anno-tip">' + esc(pdT('点击查看解答')) + '</span>' : '') +
        '</button>' + ansHtml +
        '<div class="pd-anno-ask"><input class="pd-input" data-anno-ask-input="1" placeholder="' + esc(pdT('继续追问，输入你的问题…')) + '"><button type="button" class="pd-btn pd-btn-sm pd-btn-primary" data-anno-ask-send="1">' + esc(pdT('发送')) + '</button></div>' +
        '</div>' +
        '<div class="pd-read-foot">' +
        '<button type="button" class="pd-read-nav" data-read-prev="1"' + (activeIdx <= 0 ? ' disabled' : '') + '>' + icon('chevron-left', 14) + '<span>' + esc(pdT('上一个')) + '</span></button>' +
        '<span class="pd-read-count">' + (activeIdx + 1) + ' / ' + items.length + '</span>' +
        '<button type="button" class="pd-read-nav next" data-read-next="1"' + (activeIdx >= items.length - 1 ? ' disabled' : '') + '>' + icon('chevron-right', 14) + '<span>' + esc(pdT('下一个')) + '</span></button>' +
        '</div>';
    }

    var sr = stage.getBoundingClientRect();
    var availW = Math.max(240, sr.width - 24);
    var popW = Math.min(680, Math.min(availW, Math.max(320, Math.round(sr.width * 0.68))));
    var ratioH = Math.round(popW * 3 / 4);
    var maxH = Math.min(sr.height - 24, Math.max(280, ratioH));
    pop.style.width = popW + 'px';
    pop.style.minHeight = Math.min(maxH, Math.round(popW * 0.56)) + 'px';
    pop.style.maxHeight = maxH + 'px';
    var popH = Math.min(maxH, pop.offsetHeight || maxH);
    var br = btn.getBoundingClientRect();
    var side = btn.dataset.side || 'right';
    var left = side === 'right' ? br.left - sr.left - popW - 10 : br.right - sr.left + 10;
    left = Math.max(10, Math.min(sr.width - popW - 10, left));
    var top = br.top - sr.top - popH * 0.45;
    top = Math.max(10, Math.min(sr.height - popH - 10, top));
    pop.style.left = Math.round(left) + 'px';
    pop.style.top = Math.round(top) + 'px';
  }

  function selectReadItem(view, id) {
    if (!id) { return; }
    readState.open = true;
    readState.id = id;
    var state = annoCache[docKey(view)];
    var item = state && state.items.filter(function (x) { return x.id === id; })[0];
    if (item) { scrollToAnno(view, item); }
    var btn = document.getElementById('pd-float-read-btn');
    if (btn && btn._pdDockRefresh) { btn._pdDockRefresh(); }
    renderAnnotations(view);
    syncReadingPop(view);
  }

  function stepReadItem(view, dir) {
    var items = orderedItems(view);
    if (!items.length) { return; }
    var idx = -1;
    for (var i = 0; i < items.length; i++) {
      if (items[i].id === readState.id) { idx = i; break; }
    }
    var next = Math.max(0, Math.min(items.length - 1, idx + dir));
    if (next === idx) { return; }
    selectReadItem(view, items[next].id);
  }

  /* ---------- 左侧悬浮按钮 + 问 AI 可拖拽可缩放小弹窗 ---------- */
  function renderQuickAiButton(view) {
    var stage = document.querySelector('.pd-doc-stage');
    if (!stage || !view || ctx.isImage(view.file) || !view.ws || view.ws === 'phone') { return; }
    var btn = document.getElementById('pd-float-qai-btn');
    if (!btn) {
      btn = document.createElement('button');
      btn.type = 'button';
      btn.id = 'pd-float-qai-btn';
      btn.className = 'pd-float-fab pd-float-qai-btn';
      btn.title = pdT('问 AI');
      btn.setAttribute('aria-label', pdT('问 AI'));
      btn.innerHTML = icon('messages-square', 18);
      stage.appendChild(btn);
    }
    makeEdgeDraggable(btn, {
      prefKey: 'pd.floatQaiPos',
      defaultSide: 'left',
      defaultTopPct: 0.62,
      isOpen: function () { return qaiState.open; },
      onClick: function () {
        if (qaiState.open) {
          A.closeQuickAI();
        } else {
          A.openQuickAI(view);
        }
      }
    });
    if (qaiState.open) {
      renderQuickAIWindow(view);
    }
  }

  A.openQuickAI = function (view, focusInput) {
    if (!view || !ctx.documentActive(view)) { return; }
    qaiState.open = true;
    var btn = document.getElementById('pd-float-qai-btn');
    if (btn && btn._pdDockRefresh) { btn._pdDockRefresh(); }
    renderQuickAIWindow(view);
    if (!view.loaded) {
      view.loaded = true;
      ctx.runDocument(view, function () { return ctx.loadDocumentHistory(view, true); });
    }
    if (focusInput !== false) {
      requestAnimationFrame(function () {
        var inp = document.getElementById('pd-qai-input');
        if (inp) { inp.focus(); }
      });
    }
  };

  A.closeQuickAI = function () {
    qaiState.open = false;
    var win = document.getElementById('pd-qai-win');
    if (win) {
      win.classList.add('closing');
      setTimeout(function () {
        if (!qaiState.open && win.isConnected) { win.remove(); }
      }, 180);
    }
    var btn = document.getElementById('pd-float-qai-btn');
    if (btn) {
      btn.classList.remove('active');
      if (btn._pdDockRefresh) { btn._pdDockRefresh(); }
    }
  };

  function qaiMessagesHtml(view) {
    var c = view.chat;
    var turns = (c ? c.turns : []).concat(view.pending ? [view.pending] : []);
    if (!turns.length) {
      return '<div class="pd-qai-empty">' +
        '<div class="pd-qai-empty-ico">' + icon('sparkles', 20) + '</div>' +
        '<div class="pd-qai-empty-title">' + esc(pdT('对照原文随时提问')) + '</div>' +
        '<div class="pd-qai-quick-pills">' +
        '<button type="button" class="pd-qai-pill" data-qai-quick="' + esc(pdT('请用几句话总结这份文档的核心要点')) + '">' + esc(pdT('总结要点')) + '</button>' +
        '<button type="button" class="pd-qai-pill" data-qai-quick="' + esc(pdT('梳理这份文档的逻辑结构')) + '">' + esc(pdT('梳理结构')) + '</button>' +
        '<button type="button" class="pd-qai-pill" data-qai-quick="' + esc(pdT('有哪些值得深入思考或容易忽略的细节？')) + '">' + esc(pdT('关键细节')) + '</button>' +
        '</div></div>';
    }
    return turns.map(function (turn, i) {
      return '<div class="pd-qai-turn">' +
        '<div class="pd-doc-question">' + esc(turn.question) + '</div>' +
        (turn.reasoning || turn === view.pending
          ? '<details class="pd-doc-reasoning" data-turn="' + i + '"' + (turn.reasoning ? '' : ' hidden') + (turn === view.pending ? ' data-pending' : '') + '>' +
            '<summary>' + esc(pdT('模型思考')) + '</summary><div>' + esc(turn.reasoning || '') + '</div></details>'
          : '') +
        '<div class="pd-md pd-doc-answer' + (turn === view.pending ? ' pd-qai-pending' : '') + '">' +
        (turn === view.pending
          ? (turn.answer ? esc(turn.answer) : '<span class="pd-waiting-inline"><span class="pd-typing" aria-hidden="true"><i></i><i></i><i></i></span><span class="pd-waiting-text">' + esc(turn.reasoning ? pdT('正在整理回答…') : pdT('正在思考并生成回答…')) + '</span></span>')
          : ctx.md(turn.answer, { ws: view.ws, file: view.file })) +
        '</div>' +
        (turn !== view.pending && turn.answer
          ? '<div class="pd-doc-turn-acts"><button type="button" class="pd-link" data-act="doc-copy-turn" data-turn="' + i + '">' + icon('copy', 12) + esc(pdT('复制')) + '</button></div>'
          : '') +
        '</div>';
    }).join('');
  }

  function clampQaiWin(win) {
    var vw = window.innerWidth, vh = window.innerHeight;
    var w = Math.max(320, Math.min(vw - 24, qaiState.w));
    var h = Math.max(200, Math.min(vh - 24, qaiState.h));
    if (qaiState.x === null || qaiState.y === null) {
      qaiState.x = Math.min(28, Math.max(12, vw - w - 24));
      qaiState.y = Math.max(64, vh - h - 24);
    }
    var x = Math.max(8, Math.min(vw - w - 8, qaiState.x));
    var y = Math.max(8, Math.min(vh - h - 8, qaiState.y));
    qaiState.w = w; qaiState.h = h; qaiState.x = x; qaiState.y = y;
    win.style.width = Math.round(w) + 'px';
    win.style.height = Math.round(h) + 'px';
    win.style.left = Math.round(x) + 'px';
    win.style.top = Math.round(y) + 'px';
  }

  function bindQaiDragAndResize(win) {
    if (win.dataset.qaiBound) { return; }
    win.dataset.qaiBound = '1';
    win.addEventListener('pointerdown', function (e) {
      var head = e.target.closest('.pd-qai-head');
      var resizer = e.target.closest('.pd-qai-resize');
      if (head && !e.target.closest('button, select, input')) {
        e.preventDefault();
        var sx = e.clientX, sy = e.clientY;
        var ox = qaiState.x || 20, oy = qaiState.y || 80;
        win.classList.add('interacting');
        function moveDrag(ev) {
          qaiState.x = ox + (ev.clientX - sx);
          qaiState.y = oy + (ev.clientY - sy);
          clampQaiWin(win);
        }
        function upDrag() {
          document.removeEventListener('pointermove', moveDrag);
          document.removeEventListener('pointerup', upDrag);
          document.removeEventListener('pointercancel', upDrag);
          win.classList.remove('interacting');
          ctx.save('pd.qaiWin', { x: qaiState.x, y: qaiState.y, w: qaiState.w, h: qaiState.h });
        }
        document.addEventListener('pointermove', moveDrag);
        document.addEventListener('pointerup', upDrag);
        document.addEventListener('pointercancel', upDrag);
      } else if (resizer) {
        e.preventDefault();
        var rx = e.clientX, ry = e.clientY;
        var ow = qaiState.w, oh = qaiState.h;
        win.classList.add('interacting');
        function moveResize(ev) {
          qaiState.w = ow + (ev.clientX - rx);
          qaiState.h = oh + (ev.clientY - ry);
          clampQaiWin(win);
        }
        function upResize() {
          document.removeEventListener('pointermove', moveResize);
          document.removeEventListener('pointerup', upResize);
          document.removeEventListener('pointercancel', upResize);
          win.classList.remove('interacting');
          ctx.save('pd.qaiWin', { x: qaiState.x, y: qaiState.y, w: qaiState.w, h: qaiState.h });
        }
        document.addEventListener('pointermove', moveResize);
        document.addEventListener('pointerup', upResize);
        document.addEventListener('pointercancel', upResize);
      }
    });
  }

  function renderQuickAIWindow(view) {
    var btn = document.getElementById('pd-float-qai-btn');
    if (btn) { btn.classList.toggle('active', qaiState.open); }
    var win = document.getElementById('pd-qai-win');
    if (!qaiState.open || !view || !ctx.documentActive(view)) {
      if (win) { win.remove(); }
      return;
    }
    if (!win) {
      win = document.createElement('section');
      win.id = 'pd-qai-win';
      win.className = 'pd-qai-win';
      win.setAttribute('aria-label', pdT('问 AI'));
      win.innerHTML = '<header class="pd-qai-head">' +
        '<span class="pd-qai-title">' + icon('sparkles', 15) + '<span>' + esc(pdT('问 AI')) + '</span></span>' +
        '<div class="pd-qai-head-acts">' +
        '<button type="button" class="pd-icon-btn" data-qai-new="1" title="' + esc(pdT('新建对话')) + '" aria-label="' + esc(pdT('新建对话')) + '">' + icon('plus', 15) + '</button>' +
        '<button type="button" class="pd-icon-btn" data-go="' + esc(ctx.documentURL(view.ws, view.file) + '?ask') + '" title="' + esc(pdT('打开完整问答页')) + '" aria-label="' + esc(pdT('打开完整问答页')) + '">' + icon('maximize', 14) + '</button>' +
        '<button type="button" class="pd-icon-btn" data-qai-close="1" title="' + esc(pdT('关闭')) + '" aria-label="' + esc(pdT('关闭')) + '">' + icon('x', 15) + '</button>' +
        '</div></header>' +
        '<div class="pd-qai-msgs" id="pd-qai-msgs"></div>' +
        '<div class="pd-qai-compose">' +
        '<div id="pd-qai-meta"></div>' +
        '<div class="pd-qai-input-row">' +
        '<textarea id="pd-qai-input" class="pd-input" rows="2" maxlength="4000" placeholder="' + esc(pdT('直接针对原文提问，Enter 发送…')) + '"></textarea>' +
        '<div class="pd-qai-send-col">' +
        '<button type="button" class="pd-icon-btn pd-qai-stop" id="pd-qai-stop" data-act="doc-interrupt" title="' + esc(pdT('打断执行')) + '" hidden>' + icon('square', 14) + '</button>' +
        '<button type="button" class="pd-btn pd-btn-primary pd-qai-send" id="pd-qai-send" data-qai-send="1" aria-label="' + esc(pdT('发送')) + '">' + icon('send', 15) + '</button>' +
        '</div></div></div>' +
        '<div class="pd-qai-resize" title="' + esc(pdT('拖拽调整大小')) + '"></div>';
      document.body.appendChild(win);
      clampQaiWin(win);
      bindQaiDragAndResize(win);
    }

    var msgs = win.querySelector('#pd-qai-msgs');
    if (msgs) {
      msgs.innerHTML = qaiMessagesHtml(view);
      msgs.scrollTop = msgs.scrollHeight;
      if (view.chat && view.chat.turns && view.chat.turns.length) { ctx.mermaidScan(); }
    }
    var meta = win.querySelector('#pd-qai-meta');
    if (meta) {
      var mHtml = '';
      if (view.error) { mHtml += '<div class="pd-warn" style="margin:0 0 6px;padding:6px 8px;font-size:0.75rem">' + esc(view.error) + '</div>'; }
      if (view.quote) {
        mHtml += '<div class="pd-doc-quote" style="margin-bottom:6px;padding:6px 8px"><div class="pd-doc-quote-head">' + icon('messages-square', 13) +
          '<span>' + esc(pdT('已引用：') + (view.quote.selected || '').slice(0, 40)) + '</span>' +
          '<button type="button" class="pd-icon-btn" data-qai-clear-quote="1">' + icon('x', 13) + '</button></div></div>';
      }
      meta.innerHTML = mHtml;
    }
    var stopBtn = win.querySelector('#pd-qai-stop');
    var sendBtn = win.querySelector('#pd-qai-send');
    if (stopBtn) { stopBtn.hidden = !(view.busy && view.pending); }
    if (sendBtn) { sendBtn.disabled = !!view.busy; }
    var inp = win.querySelector('#pd-qai-input');
    if (inp && document.activeElement !== inp && inp.value !== (view.draft || '')) {
      inp.value = view.draft || '';
    }
  }

  function sendFromQuickAI(view, textOverride) {
    if (!view || !ctx.documentActive(view) || view.busy) { return; }
    var inp = document.getElementById('pd-qai-input');
    var raw = typeof textOverride === 'string' ? textOverride : (inp ? inp.value : (view.draft || ''));
    if (!raw.trim() && !view.quote) { return; }
    var item = ctx.buildDocQuestionItem(view, raw);
    view.draft = '';
    view.quote = null;
    view.docAttachments = [];
    view.followUp = null;
    if (inp) { inp.value = ''; }
    ctx.startDocQuestionTurn(view, item);
  }

  A.onPreviewReady = function (view, body) {
    if (!view || !body) { return; }
    renderFloatOutline(view);
    renderFloatTopLevel(view);
    renderReadingButton(view);
    renderQuickAiButton(view);
    syncHeaderToggles();
    A.syncAnnotations(view, A.isAutoAnnoEnabled());

    if (!body.dataset.pdDblBound) {
      body.dataset.pdDblBound = '1';
      body.addEventListener('dblclick', function (e) {
        if (!A.isDoubleTapEnabled()) { return; }
        if (e.target.closest('.pd-anno-dot, .pd-anno-layer, .pd-doc-nav-footer, button, a')) { return; }
        var block = e.target.closest('p,li,h1,h2,h3,h4,h5,h6,blockquote,pre');
        if (!block) { return; }
        var c = blockContextAround(block);
        if (c.anchor) { A.triggerContextExplain(view, c.anchor, c.before, c.after); }
      });
    }
  };

  function blockContextAround(block) {
    var body = document.getElementById('doc-preview-body');
    if (!body || !block) { return { anchor: '', before: '', after: '' }; }
    var blocks = Array.prototype.slice.call(body.querySelectorAll('h1,h2,h3,h4,h5,h6,p,li,blockquote,pre'));
    var idx = blocks.indexOf(block);
    var anchor = (block.innerText || block.textContent || '').trim();
    if (idx < 0) { return { anchor: anchor, before: '', after: '' }; }
    var before = blocks.slice(Math.max(0, idx - 3), idx).map(function (b) { return (b.innerText || b.textContent || '').trim(); }).filter(Boolean).join('\n');
    var after = blocks.slice(idx + 1, idx + 4).map(function (b) { return (b.innerText || b.textContent || '').trim(); }).filter(Boolean).join('\n');
    return { anchor: anchor, before: before, after: after };
  }

  A.onScroll = function (view) {
    if (floatOutlineOpen) { syncFloatOutlinePop(view); }
    if (topLevelOpen) { syncFloatTopLevelPop(view); }
    scheduleAutoVisible(view);
  };

  A.onDocumentRender = function (view) {
    if (qaiState.open) { renderQuickAIWindow(view); }
    if (readState.open) { syncReadingPop(view); }
  };

  A.onLayoutChange = function (view) {
    if (!view || !ctx || !ctx.documentActive(view)) { return; }
    renderAnnotations(view);
    requestWebLocations(view);
    if (readState.open) { syncReadingPop(view); }
    if (floatOutlineOpen) { syncFloatOutlinePop(view); }
    if (topLevelOpen) { syncFloatTopLevelPop(view); }
    if (quickMenuOpen) { syncReadQuickMenu(view); }
  };

  A.onWebTocUpdated = function (view) {
    if (!view || !ctx || !ctx.documentActive(view)) { return; }
    renderFloatOutline(view);
    renderFloatTopLevel(view);
    requestWebLocations(view);
  };

  A.onWebRects = function (view, msg) {
    if (!view || !ctx || !ctx.documentActive(view) || !msg) { return; }
    var prevTop = webBridge.scrollTop;
    var map = {};
    var list = Array.isArray(msg.rects) ? msg.rects : [];
    for (var i = 0; i < list.length; i++) {
      var r = list[i];
      if (r && r.id) { map[r.id] = { left: +r.left || 0, top: +r.top || 0 }; }
    }
    webBridge.rectsById = map;
    webBridge.scrollTop = +msg.scrollTop || 0;
    webBridge.scrollHeight = +msg.scrollHeight || 0;
    webBridge.clientHeight = +msg.clientHeight || 0;
    renderAnnotations(view);
    if (Math.abs((webBridge.scrollTop || 0) - (prevTop || 0)) > 80) {
      scheduleAutoVisible(view);
    }
  };

  A.onOutsideTap = function () {
    var view = ctx && ctx.documentView && ctx.documentView();
    if (quickMenuOpen) { closeReadQuickMenu(); }
    if (floatOutlineOpen) {
      floatOutlineOpen = false;
      syncFloatOutlinePop(view);
      var ob = document.getElementById('pd-float-outline-btn');
      if (ob && ob._pdDockRefresh) { ob._pdDockRefresh(); }
    }
    if (topLevelOpen) {
      topLevelOpen = false;
      syncFloatTopLevelPop(view);
      var tb = document.getElementById('pd-float-toplevel-btn');
      if (tb && tb._pdDockRefresh) { tb._pdDockRefresh(); }
    }
    if (readState.open) {
      A.closeReadingWindow();
      if (view) { renderAnnotations(view); }
    }
    if (qaiState.open) { A.closeQuickAI(); }
  };

  A.onDocumentLeave = function () {
    clearTimeout(autoVisTimer);
    pendingCtx = null;
    webBridge.rectsById = {};
    webBridge.seq = 0;
    quickMenuOpen = false;
    floatOutlineOpen = false;
    topLevelOpen = false;
    readState.open = false;
    readState.id = '';
    var qm = document.getElementById('pd-read-quick-menu');
    if (qm) { qm.remove(); }
    var pop = document.getElementById('pd-float-outline-pop');
    if (pop) { pop.remove(); }
    var topPop = document.getElementById('pd-float-toplevel-pop');
    if (topPop) { topPop.remove(); }
    var readPop = document.getElementById('pd-float-read-pop');
    if (readPop) { readPop.remove(); }
    var histDock = document.getElementById('pd-doc-hist-dock');
    if (histDock) { histDock.remove(); }
    var win = document.getElementById('pd-qai-win');
    if (win) { win.remove(); }
  };

  document.addEventListener('click', function (e) {
    var view = ctx && ctx.documentView && ctx.documentView();
    var dot = e.target.closest('[data-anno-dot]');
    if (dot && view) {
      e.preventDefault();
      handleDotClick(view, dot.dataset.annoDot);
      return;
    }
    var docHistJump = e.target.closest('[data-doc-hist-jump]');
    if (docHistJump && view) {
      e.preventDefault();
      A.jumpDocTurn(view, +docHistJump.dataset.docHistJump);
      return;
    }
    var closeBtn = e.target.closest('[data-anno-close]');
    if (closeBtn && view) {
      e.preventDefault();
      annoOpenState[closeBtn.dataset.annoClose] = 0;
      renderAnnotations(view);
      if (readState.open) { syncReadingPop(view); }
      return;
    }
    var detailClose = e.target.closest('[data-read-detail-close]');
    if (detailClose && view) {
      e.preventDefault();
      if (readState.id) { annoOpenState[readState.id] = 0; }
      renderAnnotations(view);
      syncReadingPop(view);
      return;
    }
    var fuBtn = e.target.closest('[data-anno-fu]');
    if (fuBtn && view) {
      e.preventDefault();
      handleFollowUpClick(view, fuBtn.dataset.annoFu, +fuBtn.dataset.fuIdx);
      return;
    }
    var askSend = e.target.closest('[data-anno-ask-send]');
    if (askSend && view) {
      e.preventDefault();
      var askWrap = askSend.closest('.pd-anno-ask');
      var askInput = askWrap && askWrap.querySelector('[data-anno-ask-input]');
      var askQ = askInput ? askInput.value : '';
      if (askInput) { askInput.value = ''; }
      askCustomQuestion(view, readState.id, askQ);
      return;
    }
    if (e.target.closest('[data-float-outline-close]')) {
      floatOutlineOpen = false;
      syncFloatOutlinePop(view);
      var ob = document.getElementById('pd-float-outline-btn');
      if (ob && ob._pdDockRefresh) { ob._pdDockRefresh(); }
      return;
    }
    if (e.target.closest('[data-toplevel-close]')) {
      topLevelOpen = false;
      syncFloatTopLevelPop(view);
      var tb0 = document.getElementById('pd-float-toplevel-btn');
      if (tb0 && tb0._pdDockRefresh) { tb0._pdDockRefresh(); }
      return;
    }
    var tlJump = e.target.closest('[data-toplevel-jump]');
    if (tlJump && view) {
      e.preventDefault();
      topLevelOpen = false;
      syncFloatTopLevelPop(view);
      ctx.docJumpHeading(+tlJump.dataset.toplevelJump);
      return;
    }
    var rqAct = e.target.closest('[data-read-quick-act]');
    if (rqAct && view) {
      e.preventDefault();
      var act = rqAct.dataset.readQuickAct;
      closeReadQuickMenu();
      if (act === 'toggle-dots') { A.toggleDots(view); }
      else if (act === 'extract-visible') { A.extractVisibleAnnotations(view, { force: true }); }
      else if (act === 'open-panel') {
        if (readState.open) { A.closeReadingWindow(); renderAnnotations(view); }
        else { openReadingWindow(view); }
      }
      return;
    }
    var readClose = e.target.closest('[data-read-close]');
    if (readClose) {
      e.preventDefault();
      A.closeReadingWindow();
      return;
    }
    var readItem = e.target.closest('[data-read-item]');
    if (readItem && view) {
      e.preventDefault();
      selectReadItem(view, readItem.dataset.readItem);
      return;
    }
    var readJump = e.target.closest('[data-read-jump]');
    if (readJump && view) {
      e.preventDefault();
      var stJump = annoCache[docKey(view)];
      var itemJump = stJump && stJump.items.filter(function (x) { return x.id === readJump.dataset.readJump; })[0];
      if (itemJump) { scrollToAnno(view, itemJump); }
      return;
    }
    var readPrev = e.target.closest('[data-read-prev]');
    if (readPrev && view) {
      e.preventDefault();
      stepReadItem(view, -1);
      return;
    }
    var readNext = e.target.closest('[data-read-next]');
    if (readNext && view) {
      e.preventDefault();
      stepReadItem(view, 1);
      return;
    }
    var readVis = e.target.closest('[data-read-vis]');
    if (readVis && view) {
      e.preventDefault();
      A.extractVisibleAnnotations(view, { force: true });
      return;
    }
    var readRegen = e.target.closest('[data-read-regen]');
    if (readRegen && view) {
      e.preventDefault();
      A.extractAnnotations(view, true);
      return;
    }
    if (e.target.closest('[data-qai-close]')) {
      A.closeQuickAI();
      return;
    }
    if (e.target.closest('[data-qai-new]') && view && !view.busy) {
      view.chat = null; view.queued = []; view.error = ''; view.quote = null;
      renderQuickAIWindow(view);
      return;
    }
    if (e.target.closest('[data-qai-clear-quote]') && view) {
      view.quote = null;
      renderQuickAIWindow(view);
      return;
    }
    if (e.target.closest('[data-qai-send]') && view) {
      sendFromQuickAI(view);
      return;
    }
    var quick = e.target.closest('[data-qai-quick]');
    if (quick && view) {
      sendFromQuickAI(view, quick.dataset.qaiQuick);
      return;
    }
    if (quickMenuOpen && e.target.closest && !e.target.closest('#pd-read-quick-menu, #pd-float-read-btn')) {
      closeReadQuickMenu();
    }
    if (floatOutlineOpen && e.target.closest && !e.target.closest('#pd-float-outline-pop, #pd-float-outline-btn')) {
      floatOutlineOpen = false;
      syncFloatOutlinePop(view);
      var ob2 = document.getElementById('pd-float-outline-btn');
      if (ob2 && ob2._pdDockRefresh) { ob2._pdDockRefresh(); }
    }
    if (topLevelOpen && e.target.closest && !e.target.closest('#pd-float-toplevel-pop, #pd-float-toplevel-btn')) {
      topLevelOpen = false;
      syncFloatTopLevelPop(view);
      var tb2 = document.getElementById('pd-float-toplevel-btn');
      if (tb2 && tb2._pdDockRefresh) { tb2._pdDockRefresh(); }
    }
    if (readState.open && e.target.closest && !e.target.closest('#pd-float-read-pop, #pd-float-read-btn, #pd-read-quick-menu, [data-anno-dot]')) {
      A.closeReadingWindow();
      renderAnnotations(view);
    }
    if (qaiState.open && e.target.closest && !e.target.closest('#pd-qai-win, #pd-float-qai-btn')) {
      A.closeQuickAI();
    }
  });

  document.addEventListener('pointerdown', function (e) {
    if (!e.target || !e.target.closest) { return; }
    var view = ctx && ctx.documentView && ctx.documentView();
    if (quickMenuOpen && !e.target.closest('#pd-read-quick-menu, #pd-float-read-btn')) {
      closeReadQuickMenu();
    }
    if (floatOutlineOpen && !e.target.closest('#pd-float-outline-pop, #pd-float-outline-btn')) {
      floatOutlineOpen = false;
      syncFloatOutlinePop(view);
      var ob3 = document.getElementById('pd-float-outline-btn');
      if (ob3 && ob3._pdDockRefresh) { ob3._pdDockRefresh(); }
    }
    if (topLevelOpen && !e.target.closest('#pd-float-toplevel-pop, #pd-float-toplevel-btn')) {
      topLevelOpen = false;
      syncFloatTopLevelPop(view);
      var tb3 = document.getElementById('pd-float-toplevel-btn');
      if (tb3 && tb3._pdDockRefresh) { tb3._pdDockRefresh(); }
    }
    if (readState.open && !e.target.closest('#pd-float-read-pop, #pd-float-read-btn, #pd-read-quick-menu, [data-anno-dot]')) {
      A.closeReadingWindow();
      if (view) { renderAnnotations(view); }
    }
    if (qaiState.open && !e.target.closest('#pd-qai-win, #pd-float-qai-btn')) {
      A.closeQuickAI();
    }
  }, true);

  document.addEventListener('keydown', function (e) {
    if (e.key === 'Enter' && !e.shiftKey && e.target && e.target.matches && e.target.matches('[data-anno-ask-input]')) {
      e.preventDefault();
      var wrap = e.target.closest('.pd-anno-ask');
      var send = wrap && wrap.querySelector('[data-anno-ask-send]');
      if (send) { send.click(); }
    }
  });

  document.addEventListener('input', function (e) {
    if (e.target && e.target.id === 'pd-qai-input') {
      var view = ctx && ctx.documentView && ctx.documentView();
      if (view) { view.draft = e.target.value; }
    }
  });

  document.addEventListener('keydown', function (e) {
    if (e.target && e.target.id === 'pd-qai-input' && e.key === 'Enter' && !e.shiftKey && !e.isComposing) {
      e.preventDefault();
      var view = ctx && ctx.documentView && ctx.documentView();
      if (view) { sendFromQuickAI(view); }
    }
  });

  /** refreshAnnotationsFromServer：其他端更新批注后重新拉取当前文档的批注 */
  function refreshAnnotationsFromServer(view) {
    if (!view || !view.ws || !ctx || !ctx.documentActive(view)) { return; }
    var k = docKey(view);
    var base = ctx.documentBase(view.ws);
    var q = ctx.documentQuery(view.file);
    ctx.api('GET', base + '/document-annotations' + q).then(function (res) {
      if (!view || view.ws !== (ctx.documentView() || {}).ws || view.file !== (ctx.documentView() || {}).file) { return; }
      annoCache[k] = {
        contentHash: res.contentHash || '',
        scanned: !!res.scanned,
        chatId: res.chatId || '',
        items: Array.isArray(res.items) ? res.items : []
      };
      if (ctx.documentActive(view)) {
        renderAnnotations(view);
        requestWebLocations(view);
        if (readState.open) { syncReadingPop(view); }
      }
    }).catch(function () {});
  }

  /** onRemoteAnnotations：收到其他端批注更新事件时同步刷新当前文档 */
  A.onRemoteAnnotations = function (data) {
    if (!ctx || !data) { return; }
    var view = ctx.documentView && ctx.documentView();
    if (view && view.ws === data.workspaceId && view.file === data.path) {
      refreshAnnotationsFromServer(view);
    }
  };

  A.refreshAnnotationsFromServer = refreshAnnotationsFromServer;

  /* ---------- 文档 AI 对话历史悬浮导航（鼠标悬浮出现） ---------- */
  function buildDocTurns(view) {
    var c = view && view.chat;
    if (!c) { return []; }
    var turns = Array.isArray(c.turns) ? c.turns : [];
    if (view.pending) { turns = turns.concat([view.pending]); }
    return turns.filter(function (t) { return t && (t.question || t.answer); });
  }

  function syncDocChatHistoryRail(view) {
    var el = document.getElementById('doc-chat');
    var msgs = document.getElementById('doc-msgs');
    if (!el || !msgs || !view || !ctx.documentActive(view)) {
      var old = document.querySelector('.pd-hist-dock');
      if (old) { old.remove(); }
      return;
    }
    var turns = buildDocTurns(view);
    var dock = document.getElementById('pd-doc-hist-dock');
    if (!turns.length) {
      if (dock) { dock.remove(); }
      return;
    }
    if (!dock) {
      dock = document.createElement('div');
      dock.id = 'pd-doc-hist-dock';
      dock.className = 'pd-hist-dock pd-hist-doc';
      el.appendChild(dock);
    }
    var itemsHtml = turns.map(function (t, i) {
      var q = String(t.question || '').trim();
      var a = String(t.answer || '').trim();
      var timeText = '';
      return '<button type="button" class="pd-hist-dot' + (i === 0 ? ' active' : '') + '" data-doc-hist-jump="' + i + '" aria-label="' + esc(pdT('AI 历史') + ' ' + (i + 1)) + '">' +
        '<span class="pd-hist-dot-core"></span>' +
        '<span class="pd-hist-card" role="tooltip">' +
        '<span class="pd-hist-card-q">' + esc(q.slice(0, 160)) + '</span>' +
        (a ? '<span class="pd-hist-card-a">' + esc(a.replace(/\s+/g, ' ').slice(0, 160)) + '</span>' : '') +
        '<span class="pd-hist-card-meta"><span>' + (i + 1) + pdT(' / ') + turns.length + '</span>' + (timeText ? '<span>' + esc(timeText) + '</span>' : '') + '</span>' +
        '</span></button>';
    }).join('');
    dock.innerHTML = '<div class="pd-hist-handle" title="' + esc(pdT('AI 历史')) + '" aria-label="' + esc(pdT('AI 历史')) + '">' + icon('history', 14) + '</div><div class="pd-hist-rail">' + itemsHtml + '</div>';
  }

  A.onDocChatRender = function (view) {
    if (!view || !ctx || !ctx.documentActive(view)) { return; }
    syncDocChatHistoryRail(view);
  };

  A.jumpDocTurn = function (view, index) {
    var msgs = document.getElementById('doc-msgs');
    if (!msgs || !view) { return; }
    var target = msgs.querySelector('[data-doc-turn="t-' + index + '"]');
    if (!target) { return; }
    var mr = msgs.getBoundingClientRect(), tr = target.getBoundingClientRect();
    msgs.scrollTo({ top: msgs.scrollTop + (tr.top - mr.top) - 12, behavior: 'smooth' });
    target.classList.add('pd-hist-flash');
    setTimeout(function () { target.classList.remove('pd-hist-flash'); }, 1200);
  };
})();
