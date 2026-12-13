/** 桌面端的远程画面与输入控制。 */
(function () {
  'use strict';

  var active;
  var tr = PdI18n.text;

  function close() {
    if (!active) { return; }
    active.dispose();
    active = null;
  }

  function mount(root, ctx) {
    if (active && active.root === root && root.querySelector('.pd-control-area')) { return; }
    close();
    root.innerHTML = '<header class="pd-head">' + ctx.back + '<div class="pd-head-main"><div class="pd-head-title"></div></div>' +
      '<button class="pd-btn pd-btn-primary" id="pd-control-connect"></button></header>' +
      '<div class="pd-control-actions" hidden><select class="pd-input" id="pd-control-display"></select><select class="pd-input" id="pd-control-window"></select>' +
      '<button class="pd-btn" id="pd-control-refresh"></button><button class="pd-btn" id="pd-control-text"></button>' +
      '<button class="pd-btn" id="pd-control-image"></button><button class="pd-btn" id="pd-control-file"></button>' +
      '<input type="file" id="pd-control-image-input" accept="image/*" multiple hidden><input type="file" id="pd-control-file-input" multiple hidden></div>' +
      '<div class="pd-control-area"><div class="pd-empty" role="status"></div><img alt="" tabindex="0" draggable="false" hidden></div>';
    root.querySelector('.pd-head-title').textContent = tr('电脑遥控') + ' · ' + ctx.name;
    var connectButton = root.querySelector('#pd-control-connect');
    var tools = root.querySelector('.pd-control-actions');
    var display = root.querySelector('#pd-control-display');
    var windows = root.querySelector('#pd-control-window');
    var refresh = root.querySelector('#pd-control-refresh');
    var text = root.querySelector('#pd-control-text');
    var image = root.querySelector('#pd-control-image');
    var file = root.querySelector('#pd-control-file');
    var imageInput = root.querySelector('#pd-control-image-input');
    var fileInput = root.querySelector('#pd-control-file-input');
    var frame = root.querySelector('img');
    var note = root.querySelector('[role=status]');
    display.setAttribute('aria-label', tr('显示器'));
    windows.setAttribute('aria-label', tr('切换窗口'));
    frame.alt = tr('远程屏幕');
    refresh.textContent = tr('刷新窗口');
    text.textContent = tr('输入文字');
    image.textContent = tr('上传图片');
    file.textContent = tr('上传文件');
    var socket, timer, url, fetchFrame, pointer;
    var disposed = false, state, ready = false, connecting = false, lastMotion = 0;
    var apiBase = ctx.base + '/api/control';

    function drawState(st) {
      state = st;
      var caps = st.capabilities || {};
      connectButton.disabled = connecting || (!ready && (!st.enabled || !caps.supported || caps.screenLocked));
      connectButton.textContent = tr(ready ? '断开控制' : '开始控制');
      note.textContent = !st.enabled ? tr('请先在目标电脑的「我 → 安全」开启电脑遥控') :
        !caps.supported ? tr('目标电脑暂不支持电脑遥控') :
        caps.screenLocked ? tr('请先在目标电脑上解锁') :
        ready ? tr('正在读取远程屏幕…') : tr('点击「开始控制」查看屏幕并使用鼠标和键盘');
      if (st.overridePaused) { note.textContent = tr('目标电脑正在使用本机鼠标，远控已暂停'); }
      tools.hidden = !ready;
      display.replaceChildren();
      (st.displays || []).forEach(function (d) {
        var o = new Option(d.name || d.id, d.id, false, d.id === st.activeDisplayId);
        display.add(o);
      });
    }

    function send(command) {
      if (socket && ready && socket.readyState === WebSocket.OPEN) { socket.send(JSON.stringify(command)); }
    }

    function stop() {
      if (pointer) { send({type: 'mouse_up', button: pointer.button}); }
      send({type: 'release_all'});
      ready = connecting = false;
      clearTimeout(timer);
      if (fetchFrame) { fetchFrame.abort(); }
      if (socket) { var old = socket; socket = null; old.close(); }
      if (url) { URL.revokeObjectURL(url); url = ''; }
      pointer = null;
      frame.hidden = true;
      note.hidden = false;
      tools.hidden = true;
      if (state && !disposed) { drawState(state); }
    }

    active = { root: root, dispose: function () { disposed = true; stop(); } };
    connectButton.textContent = tr('开始控制');
    connectButton.disabled = true;
    note.textContent = tr('正在读取…');

    function errText(err, fallback) {
      return PdI18n.error(err) || fallback || tr('网络不太稳定，请稍后重试');
    }

    function readStatus() {
      return ctx.api('GET', apiBase + '/status').then(function (st) {
        if (!disposed && !connecting && !ready) { drawState(st); }
        return st;
      }).catch(function (error) { if (!disposed) { note.textContent = errText(error, tr('读取失败')); } });
    }

    function updateWindows() {
      ctx.api('GET', apiBase + '/windows').then(function (result) {
        if (disposed || !ready) { return; }
        windows.replaceChildren(new Option(tr('切换窗口'), ''));
        (result.windows || []).forEach(function (win) {
          windows.add(new Option([win.app, win.title].filter(Boolean).join(' · '), win.id));
        });
      }).catch(function (error) { if (!disposed && ready) { ctx.toast(errText(error)); } });
    }

    function uploadFiles(list) {
      var files = Array.prototype.slice.call(list || []);
      if (!ready || !files.length) { return; }
      var form = new FormData();
      files.forEach(function (item) { form.append('file', item, item.name); });
      ctx.toast(tr('正在上传图片或文件…'));
      PdI18n.fetch(apiBase + '/file', {method: 'POST', body: form, credentials: 'same-origin'}).then(function (response) {
        return response.text().then(function (text) {
          var data = null;
          try { data = text ? JSON.parse(text) : null; } catch (_) {}
          if (!response.ok) { throw new Error(PdI18n.error(data && data.message) || tr('上传失败')); }
          return data;
        });
      }).then(function (data) {
        var names = ((data && data.files) || []).map(function (item) { return item.name; });
        ctx.toast(names.length ? tr('已上传并粘贴：') + names.join('、') : tr('已上传并粘贴'));
      }).catch(function (error) {
        if (!disposed) { ctx.toast(errText(error, tr('上传失败'))); }
      }).finally(function () {
        imageInput.value = '';
        fileInput.value = '';
      });
    }

    async function capture() {
      if (!ready || disposed) { return; }
      var request = new AbortController();
      var selected = display.value;
      fetchFrame = request;
      try {
        var response = await PdI18n.fetch(apiBase + '/screen?maxEdge=1920&quality=72&displayId=' + encodeURIComponent(selected), {signal: request.signal, keepAbort: true});
        if (!response.ok) {
          var errData = await response.json().catch(function () { return {}; });
          throw new Error(PdI18n.error(errData && errData.message) || tr('读取失败'));
        }
        var image = await response.blob();
        if (disposed || !ready || fetchFrame !== request || selected !== display.value) { return; }
        var next = URL.createObjectURL(image);
        if (url) { URL.revokeObjectURL(url); }
        url = next;
        frame.src = url;
        frame.hidden = false;
        note.hidden = true;
      } catch (error) {
        if (!disposed && ready && fetchFrame === request && (!error || (error.name !== 'AbortError' && error.causeName !== 'AbortError'))) {
          frame.hidden = true;
          note.hidden = false;
          note.textContent = errText(error, tr('读取失败'));
        }
      } finally {
        if (ready && !disposed && fetchFrame === request) { timer = setTimeout(capture, 400); }
      }
    }

    connectButton.onclick = async function () {
      if (ready) { stop(); readStatus(); return; }
      var latest = await readStatus();
      if (disposed || connecting || ready || !latest || !latest.enabled || !latest.capabilities.supported || latest.capabilities.screenLocked) { return; }
      connecting = true;
      drawState(latest);
      var scheme = location.protocol === 'https:' ? 'wss://' : 'ws://';
      var current = new WebSocket(scheme + location.host + ctx.base + '/control/ws');
      socket = current;
      current.onmessage = function (event) {
        if (socket !== current) { return; }
        var message;
        try { message = JSON.parse(event.data); } catch (_) { return; }
        if (message.type === 'state') {
          var first = !ready;
          ready = true;
          connecting = false;
          drawState(message.state);
          if (first) { capture(); updateWindows(); }
        } else if (message.type === 'ping') {
          send({type: 'heartbeat'});
        } else if (message.type === 'error') {
          ctx.toast(PdI18n.error(message.message));
        }
      };
      current.onclose = function () {
        if (socket !== current || disposed) { return; }
        var wasConnecting = connecting;
        stop();
        readStatus().then(function (st) {
          if (!disposed && st && st.enabled && wasConnecting) {
            note.textContent = st.active ? tr('目标电脑正由其他设备控制') : tr('连接失败，请重试');
          }
        });
      };
    };
    display.onchange = function () {
      send({type: 'set_display', displayId: display.value});
      frame.hidden = true;
      clearTimeout(timer);
      if (fetchFrame) { fetchFrame.abort(); }
      capture();
    };
    windows.onchange = function () {
      if (windows.value) { send({type: 'focus_window', windowId: windows.value}); windows.value = ''; }
    };
    refresh.onclick = updateWindows;
    image.onclick = function () { imageInput.click(); };
    file.onclick = function () { fileInput.click(); };
    imageInput.onchange = function () { uploadFiles(imageInput.files); };
    fileInput.onchange = function () { uploadFiles(fileInput.files); };
    text.onclick = function () {
      ctx.input(function (value) { send({type: 'paste', text: value}); });
    };

    function position(e) {
      var bounds = frame.getBoundingClientRect();
      if (!bounds.width || !bounds.height) { return; }
      send({type: 'move_abs', displayId: display.value,
        nx: Math.max(0, Math.min(1, (e.clientX - bounds.left) / bounds.width)),
        ny: Math.max(0, Math.min(1, (e.clientY - bounds.top) / bounds.height))});
    }
    frame.addEventListener('contextmenu', function (e) { e.preventDefault(); });
    frame.addEventListener('pointermove', function (e) {
      if (performance.now() - lastMotion < 40) { return; }
      lastMotion = performance.now();
      position(e);
    });
    frame.addEventListener('pointerdown', function (e) {
      var button = ['left', 'middle', 'right'][e.button];
      if (!button || pointer || !ready) { return; }
      e.preventDefault();
      frame.focus();
      frame.setPointerCapture(e.pointerId);
      pointer = { id: e.pointerId, button: button };
      position(e);
      send({type: 'mouse_down', button: button});
    });
    function releasePointer(e) {
      if (!pointer || e.pointerId !== pointer.id) { return; }
      if (e.type === 'pointerup') { position(e); }
      send({type: 'mouse_up', button: pointer.button});
      pointer = null;
    }
    ['pointerup', 'pointercancel', 'lostpointercapture'].forEach(function (event) { frame.addEventListener(event, releasePointer); });
    frame.addEventListener('wheel', function (e) {
      e.preventDefault();
      send({type: 'scroll', dx: Math.round(e.deltaX), dy: -Math.round(e.deltaY)});
    }, {passive: false});
    frame.addEventListener('keydown', function (e) {
      if (!ready || e.isComposing || ['Shift', 'Alt', 'Meta', 'Control', 'Process', 'Unidentified'].indexOf(e.key) >= 0) { return; }
      if ((e.ctrlKey || e.metaKey) && e.key.toLowerCase() === 'v') { return; }
      var mods = [];
      if (e.ctrlKey) { mods.push('ctrl'); }
      if (e.metaKey) { mods.push('cmd'); }
      if (e.altKey) { mods.push('alt'); }
      if (e.shiftKey) { mods.push('shift'); }
      var key = ({' ': 'space', ArrowUp: 'up', ArrowDown: 'down', ArrowLeft: 'left', ArrowRight: 'right'})[e.key] || e.key.toLowerCase();
      e.preventDefault();
      if (e.key.length === 1 && !e.ctrlKey && !e.metaKey && !e.altKey) { send({type: 'text', text: e.key}); }
      else { send({type: mods.length ? 'shortcut' : 'key_tap', key: key, mods: mods}); }
    });
    frame.addEventListener('paste', function (e) {
      var value = e.clipboardData && e.clipboardData.getData('text');
      if (value) { e.preventDefault(); send({type: 'paste', text: value}); }
    });
    readStatus();
  }

  window.addEventListener('pagehide', close);
  window.PDControl = { mount: mount, close: close };
})();
