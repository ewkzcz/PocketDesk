/**
 * ACP 驱动（Agent Client Protocol，JSON-RPC over stdio）：用于 DSH，也可接入任何支持 ACP 的 Agent。
 */
package agent

import (
	"context"
	_ "embed"
	"encoding/json"
	"errors"
	"fmt"
	"log/slog"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/ewkzcz/pocketdesk/server/internal/sysenv"
)

//go:embed dsh_stream.mjs
var dshStreamPlugin []byte

/** resolveAGYProxyEnv：为 AGY 补全代理环境变量的探测函数（测试时可替换） */
var resolveAGYProxyEnv = autoProxyEnv

/** ACPDriver：ACP 接入，kind 决定登记名 */
type ACPDriver struct {
	Name string
}

/** Kind：类型 */
func (d ACPDriver) Kind() string { return d.Name }

/** acpProc：一个 ACP 会话 */
type acpProc struct {
	*rpcConn
	kind      string
	opt       Options
	mu        sync.Mutex
	sessionID string
	loading   bool
	// run：本次进程的编号；msgSeq、thinkSeq：回复与思考的段落序号。
	// 编号带上 run，进程重启后序号从 0 开始也不会和同一会话里以前的消息重复
	run            string
	msgSeq         int
	thinkSeq       int
	thinking       bool
	liveMsg        bool
	liveThink      bool
	liveThinkCount int
	liveMsgQueue   []string
	liveTools      map[string]bool
	buf            strings.Builder
	turnCtx        context.Context
	cancel         context.CancelFunc
	tools          map[string]acpTool
}

/** acpTool：已开始的工具调用，审批请求只带编号时据此补全内容 */
type acpTool struct {
	title string
	kind  string
	input map[string]any
}

/**
 * Start：启动并完成握手
 *
 * 处理流程：
 * 1、启动进程，按消息类型分发
 * 2、initialize 协商版本
 * 3、有旧会话且对方支持时 session/load，否则 session/new
 * 4、记下可选模型；指定了模型时切换过去
 */
func (d ACPDriver) Start(ctx context.Context, opt Options) (Process, error) {
	if len(opt.Command) == 0 {
		return nil, errors.New("未配置启动命令")
	}
	a := &acpProc{rpcConn: newRPCConn(), kind: d.Name, opt: opt, tools: map[string]acpTool{}, liveTools: map[string]bool{}, run: strconv.FormatInt(time.Now().UnixNano()/1e6%(36*36*36*36*36*36), 36)}
	// 1、启动
	env := append(EnvPath(), opt.Env...)
	cmd := append([]string{}, opt.Command...)
	cleanup := func() {}
	if d.Name == KindDSH {
		if opt.Settings != "" {
			if err := os.MkdirAll(settingsDir(), 0o700); err != nil {
				return nil, err
			}
			f, err := os.CreateTemp(settingsDir(), "dsh-provider-*.yml")
			if err != nil {
				return nil, err
			}
			_, werr := f.WriteString(opt.Settings)
			f.Close()
			if werr != nil {
				os.Remove(f.Name())
				return nil, werr
			}
			cmd = append(cmd, "--patch", f.Name())
			cleanup = func() { os.Remove(f.Name()) }
		}
		cmd = dshStreamPatchArgs(cmd)
	}
	if opt.AutoApprove && d.Name == KindDSH {
		// DSH 的完全访问模式：不进沙箱，也不再请求审批
		env = append(env, "DSH_PERMISSION_MODE=danger-full-access")
	}
	if d.Name == KindAGY {
		if len(opt.Config) > 0 {
			cmd = append(cmd, opt.Config...)
		}
		// AGY CLI 不读取系统代理，未配代理环境变量时自动探测并补齐，实现免 TUN 使用
		proxyEnv := resolveAGYProxyEnv(ctx, sysenv.Login(), env)
		if proxyEnv != nil {
			slog.Info("AGY 未配置代理，已自动补全", "proxy", proxyEnv[0])
		} else {
			slog.Info("AGY 沿用已有代理设置或直连")
		}
		env = append(env, proxyEnv...)
	}
	p, err := startLineProc(cmd, opt.Cwd, env, func(lp *lineProc, line []byte) {
		a.dispatch(line)
	})
	if err != nil {
		cleanup()
		return nil, err
	}
	go func() {
		<-p.Done()
		cleanup()
	}()
	a.attach(p)
	// 2、握手：对方收到请求就回，给固定的短等待
	var init struct {
		AgentCapabilities struct {
			LoadSession bool `json:"loadSession"`
		} `json:"agentCapabilities"`
	}
	initCtx, cancelInit := context.WithTimeout(ctx, acpHandshakeTimeout)
	err = a.call(initCtx, "initialize", map[string]any{
		"protocolVersion":    1,
		"clientCapabilities": map[string]any{"fs": map[string]bool{"readTextFile": false, "writeTextFile": false}, "terminal": false},
	}, &init)
	cancelInit()
	if err != nil {
		p.Close()
		return nil, acpStartError(d.Name, "握手", acpHandshakeTimeout, err)
	}
	// 3、会话：AGY 要先联网校验登录再取模型列表，等待时间按类型区分
	wait := acpSessionTimeout(d.Name)
	sessCtx, cancelSess := context.WithTimeout(ctx, wait)
	defer cancelSess()
	var ns struct {
		SessionID     string          `json:"sessionId"`
		ConfigOptions json.RawMessage `json:"configOptions"`
		Models        json.RawMessage `json:"models"`
	}
	if opt.ResumeID != "" && init.AgentCapabilities.LoadSession {
		a.mu.Lock()
		a.loading = true
		a.mu.Unlock()
		err := a.call(sessCtx, "session/load", map[string]any{"sessionId": opt.ResumeID, "cwd": opt.Cwd, "mcpServers": acpMCPServers(opt)}, &ns)
		a.mu.Lock()
		a.loading = false
		a.mu.Unlock()
		if err == nil {
			ns.SessionID = opt.ResumeID
		}
	}
	if ns.SessionID == "" {
		if err := a.call(sessCtx, "session/new", map[string]any{"cwd": opt.Cwd, "mcpServers": acpMCPServers(opt)}, &ns); err != nil {
			p.Close()
			return nil, acpStartError(d.Name, "建会话", wait, err)
		}
	}
	a.sessionID = ns.SessionID
	// 4、模型
	model := a.selectModel(sessCtx, d.Name, ns.ConfigOptions, ns.Models)
	p.emit(ev(EvSessionID, "id", a.sessionID, "model", model))
	return a, nil
}

/** acpHandshakeTimeout：握手（initialize）的等待时长 */
const acpHandshakeTimeout = 60 * time.Second

/** acpSessionTimeout：建会话的等待时长；AGY 建会话前要联网校验登录并取模型列表，网络慢时需要更久，测试时可替换 */
var acpSessionTimeout = func(kind string) time.Duration {
	if kind == KindAGY {
		return 120 * time.Second
	}
	return 60 * time.Second
}

/**
 * acpStartError：把启动失败换成用户看得懂的说明
 *
 * 处理流程：
 * 1、超时：说明等了多少秒、卡在哪一步
 * 2、AGY 登录不可用：说明是登录过期或连不上谷歌
 * 3、其他：保留原文
 */
func acpStartError(kind, step string, wait time.Duration, err error) error {
	msg := err.Error()
	if errors.Is(err, context.DeadlineExceeded) {
		secs := int(wait.Seconds())
		if kind == KindAGY {
			return fmt.Errorf("电脑连谷歌太慢，%s等了 %d 秒还没完成，请检查电脑上的代理后重试", step, secs)
		}
		return fmt.Errorf("%s超过 %d 秒没有回应，请检查电脑上的网络后重试", step, secs)
	}
	if kind == KindAGY && (strings.Contains(msg, "auth_required") || strings.Contains(msg, "not logged into")) {
		return errors.New("Antigravity 登录不可用：电脑上的登录可能已过期，或连不上谷歌，请检查代理并重新登录后重试")
	}
	return fmt.Errorf("%s失败: %w", step, err)
}

/** acpMCPServers：会话挂上的 MCP 服务，只有 PocketDesk 工具 */
func acpMCPServers(opt Options) []any {
	if len(opt.ToolsCmd) == 0 {
		return []any{}
	}
	return []any{map[string]any{"name": "pocketdesk", "command": opt.ToolsCmd[0], "args": opt.ToolsCmd[1:], "env": []any{}}}
}

/**
 * selectModel：缓存可选模型，按展示名、取值切换到指定模型，返回当前模型展示名
 */
func (a *acpProc) selectModel(ctx context.Context, kind string, rawCfg, rawModels json.RawMessage) string {
	opts, current := acpModels(rawCfg)
	useConfigOption := len(opts) > 0 || current != ""
	if !useConfigOption {
		opts, current = acpLegacyModels(rawModels)
	}
	if len(opts) > 0 {
		names := make([]string, len(opts))
		for i, o := range opts {
			names[i] = o.display
		}
		acpModelCache.Store(kind, names)
	}
	if a.opt.Model == "" || a.opt.Model == current {
		return current
	}
	for _, o := range opts {
		if o.display == a.opt.Model || o.value == a.opt.Model || strings.HasSuffix(o.display, "/"+a.opt.Model) {
			var err error
			if useConfigOption {
				err = a.call(ctx, "session/set_config_option", map[string]any{"sessionId": a.sessionID, "configId": "model", "value": o.value}, nil)
			} else {
				err = a.call(ctx, "session/set_model", map[string]any{"sessionId": a.sessionID, "modelId": o.value}, nil)
			}
			if err != nil {
				a.emit(ev(EvError, "message", "切换模型失败："+err.Error()))
				return current
			}
			return o.display
		}
	}
	a.emit(ev(EvError, "message", "没有找到模型 "+a.opt.Model+"，继续使用 "+current))
	return current
}

/**
 * dispatch：分发一行消息
 *
 * 处理流程：
 * 1、响应：交给等待中的请求
 * 2、对方请求：审批请求走审批，其他返回未实现
 * 3、通知：session/update 翻译为统一事件
 */
func (a *acpProc) dispatch(line []byte) {
	var m rpcMsg
	if json.Unmarshal(line, &m) != nil {
		return
	}
	switch {
	// 1、响应
	case m.ID != nil && m.Method == "":
		a.resolve(m)
	// 2、请求
	case m.ID != nil:
		go a.handleRequest(m)
	// 3、通知
	case m.Method == "pocketdesk/stream":
		for _, e := range a.liveStream(m.Params) {
			a.emit(e)
		}
	case m.Method == "session/update":
		a.mu.Lock()
		loading := a.loading
		a.mu.Unlock()
		if !loading {
			for _, e := range a.update(m.Params) {
				a.emit(e)
			}
		}
	}
}

/**
 * handleRequest：处理对方发来的请求
 *
 * 处理流程：
 * 1、session/request_permission：先把已输出的文本收尾，再请求审批
 * 2、按审批结果选择对应的选项 ID
 * 3、其他方法返回未实现
 */
func (a *acpProc) handleRequest(m rpcMsg) {
	if m.Method != "session/request_permission" {
		// 3、未实现
		a.reply(m.ID, nil, &rpcError{Code: -32601, Message: "method not found"})
		return
	}
	// 1、审批
	var p struct {
		ToolCall struct {
			ToolCallID string         `json:"toolCallId"`
			Title      string         `json:"title"`
			Kind       string         `json:"kind"`
			RawInput   map[string]any `json:"rawInput"`
		} `json:"toolCall"`
		Options []struct {
			OptionID string `json:"optionId"`
			Kind     string `json:"kind"`
		} `json:"options"`
	}
	json.Unmarshal(m.Params, &p)
	a.flush()
	a.mu.Lock()
	ctx := a.turnCtx
	// 请求里只带编号时（如 DSH），用之前工具开始时记下的标题、类别和参数补全
	tc := p.ToolCall
	if t, ok := a.tools[tc.ToolCallID]; ok {
		if tc.Title == "" {
			tc.Title = t.title
		}
		if tc.Kind == "" {
			tc.Kind = t.kind
		}
		if tc.RawInput == nil {
			tc.RawInput = t.input
		}
	}
	a.mu.Unlock()
	if ctx == nil {
		ctx = context.Background()
	}
	want := []string{"reject_once", "reject_always"}
	if a.opt.AutoApprove {
		want = []string{"allow_always", "allow_once"}
	} else {
		if a.opt.Approver == nil {
			a.reply(m.ID, map[string]any{"outcome": map[string]any{"outcome": "cancelled"}}, nil)
			return
		}
		d, err := a.opt.Approver.RequestApproval(ctx, ApprovalRequest{Tool: tc.Title, Kind: acpToolKind(tc.Kind, tc.RawInput, tc.Title), Summary: acpSummary(tc.Title, tc.RawInput), Input: tc.RawInput})
		if err != nil {
			a.reply(m.ID, map[string]any{"outcome": map[string]any{"outcome": "cancelled"}}, nil)
			return
		}
		if d.Allow {
			want = []string{"allow_once", "allow_always"}
			if d.Always {
				want = []string{"allow_always", "allow_once"}
			}
		}
	}
	for _, k := range want {
		for _, o := range p.Options {
			if o.Kind == k {
				a.reply(m.ID, map[string]any{"outcome": map[string]any{"outcome": "selected", "optionId": o.OptionID}}, nil)
				return
			}
		}
	}
	a.reply(m.ID, map[string]any{"outcome": map[string]any{"outcome": "cancelled"}}, nil)
}

/** update：翻译 session/update */
func (a *acpProc) update(raw json.RawMessage) []Event {
	var p struct {
		Update struct {
			SessionUpdate string          `json:"sessionUpdate"`
			Content       json.RawMessage `json:"content"`
			ToolCallID    string          `json:"toolCallId"`
			Title         string          `json:"title"`
			Kind          string          `json:"kind"`
			Status        string          `json:"status"`
			RawInput      map[string]any  `json:"rawInput"`
			Locations     []struct {
				Path string `json:"path"`
			} `json:"locations"`
		} `json:"update"`
	}
	if json.Unmarshal(raw, &p) != nil {
		return nil
	}
	u := p.Update
	switch u.SessionUpdate {
	case "agent_message_chunk":
		text := chunkText(u.Content)
		a.mu.Lock()
		if len(a.liveMsgQueue) > 0 {
			a.liveMsgQueue = a.liveMsgQueue[1:]
			a.mu.Unlock()
			return nil
		}
		if a.liveMsg {
			id := a.msgID()
			a.buf.Reset()
			a.msgSeq++
			a.liveMsg = false
			a.mu.Unlock()
			return []Event{ev(EvDone, "id", id, "text", text)}
		}
		a.buf.WriteString(text)
		id := a.msgID()
		a.mu.Unlock()
		return []Event{ev(EvDelta, "id", id, "text", text)}
	case "agent_thought_chunk":
		a.mu.Lock()
		if a.liveThinkCount > 0 {
			a.liveThinkCount--
			a.mu.Unlock()
			return nil
		}
		if a.liveThink {
			a.liveThink = false
			id := a.thinkID()
			var out []Event
			if a.thinking {
				out = append(out, ev(EvThinking, "id", id, "done", true))
				a.thinking = false
				a.thinkSeq++
			}
			a.mu.Unlock()
			return out
		}
		a.thinking = true
		id := a.thinkID()
		a.mu.Unlock()
		return []Event{ev(EvThinking, "id", id, "text", chunkText(u.Content), "delta", true)}
	case "tool_call":
		out := a.flushEvents()
		kind := acpToolKind(u.Kind, u.RawInput, u.Title)
		a.mu.Lock()
		a.tools[u.ToolCallID] = acpTool{title: u.Title, kind: u.Kind, input: u.RawInput}
		delete(a.liveTools, u.ToolCallID)
		a.mu.Unlock()
		out = append(out, ev(EvToolStart, "id", u.ToolCallID, "name", u.Title, "kind", kind, "summary", acpSummary(u.Title, u.RawInput), "input", u.RawInput))
		paths := acpToolPaths(u.Locations, u.RawInput)
		for _, fp := range paths {
			if kind == "edit" {
				out = append(out, ev(EvFileWrite, "path", fp))
			} else {
				out = append(out, ev(EvFileBase, "path", fp))
			}
		}
		if u.Status == "completed" || u.Status == "failed" {
			out = append(out, ev(EvToolEnd, "id", u.ToolCallID, "isError", u.Status == "failed"))
		}
		return out
	case "tool_call_update":
		a.mu.Lock()
		var t acpTool
		if prev, ok := a.tools[u.ToolCallID]; ok {
			t = prev
		}
		if u.Title != "" {
			t.title = u.Title
		}
		if u.Kind != "" {
			t.kind = u.Kind
		}
		if u.RawInput != nil {
			t.input = u.RawInput
		}
		a.tools[u.ToolCallID] = t
		a.mu.Unlock()
		var out []Event
		kind := acpToolKind(t.kind, t.input, t.title)
		for _, fp := range acpToolPaths(u.Locations, u.RawInput) {
			if kind == "edit" {
				out = append(out, ev(EvFileWrite, "path", fp))
			} else {
				out = append(out, ev(EvFileBase, "path", fp))
			}
		}
		if u.Status == "completed" || u.Status == "failed" {
			a.mu.Lock()
			delete(a.tools, u.ToolCallID)
			a.mu.Unlock()
			return append(out, ev(EvToolEnd, "id", u.ToolCallID, "output", Truncate(toolContentText(u.Content), 8000), "isError", u.Status == "failed"))
		}
		if partial := toolContentText(u.Content); partial != "" {
			out = append(out, ev(EvToolUpdate, "id", u.ToolCallID, "output", Truncate(partial, 8000)))
		}
		return out
	}
	return nil
}

/** liveStream：处理 DSH agent/assistant-stream 实时分片（不等整步提交） */
func (a *acpProc) liveStream(raw json.RawMessage) []Event {
	var p struct {
		SessionID string `json:"sessionId"`
		Frame     struct {
			Type  string `json:"type"`
			Chunk struct {
				Type      string `json:"type"`
				BlockType string `json:"blockType"`
				Text      string `json:"text"`
				ID        string `json:"id"`
				Name      string `json:"name"`
				Block     struct {
					Type string `json:"type"`
				} `json:"block"`
			} `json:"chunk"`
		} `json:"frame"`
	}
	if json.Unmarshal(raw, &p) != nil {
		return nil
	}
	a.mu.Lock()
	defer a.mu.Unlock()
	if a.loading || (p.SessionID != "" && a.sessionID != "" && p.SessionID != a.sessionID) {
		return nil
	}
	finishThinking := func(out []Event) []Event {
		if a.thinking {
			out = append(out, ev(EvThinking, "id", a.thinkID(), "done", true))
			a.thinking = false
			a.thinkSeq++
			if a.liveThink {
				a.liveThinkCount++
				a.liveThink = false
			}
		}
		return out
	}
	flushText := func(out []Event) []Event {
		if a.buf.Len() > 0 {
			id := a.msgID()
			out = append(out, ev(EvDone, "id", id, "text", a.buf.String()))
			if a.liveMsg {
				a.liveMsgQueue = append(a.liveMsgQueue, id)
				a.liveMsg = false
			}
			a.buf.Reset()
			a.msgSeq++
		}
		return out
	}
	switch p.Frame.Type {
	case "start":
		a.liveMsg = false
		a.liveThink = false
		return nil
	case "chunk":
		c := p.Frame.Chunk
		switch c.Type {
		case "block-start":
			if c.BlockType == "reasoning" && !a.thinking {
				a.thinking = true
				a.liveThink = true
				return []Event{ev(EvThinking, "id", a.thinkID(), "text", "", "delta", true)}
			}
		case "reasoning-delta":
			if c.Text == "" {
				return nil
			}
			a.thinking = true
			a.liveThink = true
			return []Event{ev(EvThinking, "id", a.thinkID(), "text", c.Text, "delta", true)}
		case "text-delta":
			if c.Text == "" {
				return nil
			}
			out := finishThinking(nil)
			a.buf.WriteString(c.Text)
			a.liveMsg = true
			return append(out, ev(EvDelta, "id", a.msgID(), "text", c.Text))
		case "tool-call-delta":
			if c.ID == "" || a.liveTools[c.ID] {
				return nil
			}
			a.liveTools[c.ID] = true
			out := finishThinking(nil)
			out = flushText(out)
			name := c.Name
			if name == "" {
				name = "Tool"
			}
			return append(out, ev(EvToolStart, "id", c.ID, "name", name, "kind", acpToolKind("", nil, name), "summary", name))
		case "block-end":
			if c.Block.Type == "reasoning" {
				return finishThinking(nil)
			}
			if c.Block.Type == "text" {
				return flushText(nil)
			}
		}
	}
	return nil
}

/** dshStreamPatchArgs：为真实 dsh CLI 挂上实时流式补丁，其它测试命令不变 */
func dshStreamPatchArgs(cmd []string) []string {
	if len(cmd) == 0 {
		return cmd
	}
	base := strings.ToLower(strings.TrimSuffix(filepath.Base(cmd[0]), ".exe"))
	if base != "dsh" {
		return cmd
	}
	for _, a := range cmd {
		if strings.Contains(a, "dsh-stream-patch") {
			return cmd
		}
	}
	plug, err := cachedAssetPath("dsh-stream.mjs", dshStreamPlugin)
	if err != nil {
		return cmd
	}
	plugJSON, _ := json.Marshal(plug)
	patchYML := fmt.Sprintf("- id: pocketdesk-stream\n  name: %s\n", string(plugJSON))
	patch, err := cachedAssetPath("dsh-stream-patch.yml", []byte(patchYML))
	if err != nil {
		return cmd
	}
	return append(cmd, "--patch", patch)
}

/** msgID、thinkID：当前回复段与思考段的编号（调用方持有 a.mu） */
func (a *acpProc) msgID() string   { return fmt.Sprintf("acp-%s-%d", a.run, a.msgSeq) }
func (a *acpProc) thinkID() string { return fmt.Sprintf("acp-%s-t%d", a.run, a.thinkSeq) }

/**
 * flushEvents：把已累积的回复文本收尾为 msg.done，并结束当前思考段
 * 工具调用开始前也会调用，使工具前后的回复与思考各成一段，按发生顺序显示
 */
func (a *acpProc) flushEvents() []Event {
	a.mu.Lock()
	defer a.mu.Unlock()
	var out []Event
	if a.thinking {
		out = append(out, ev(EvThinking, "id", a.thinkID(), "done", true))
		a.thinking = false
		a.thinkSeq++
	}
	if a.buf.Len() > 0 {
		out = append(out, ev(EvDone, "id", a.msgID(), "text", a.buf.String()))
		a.buf.Reset()
		a.msgSeq++
	}
	return out
}

/** flush：收尾并发出 */
func (a *acpProc) flush() {
	for _, e := range a.flushEvents() {
		a.emit(e)
	}
}

/**
 * Send：发起一轮 session/prompt，响应到达即本轮结束
 */
func (a *acpProc) Send(_ context.Context, m Message) error {
	ctx, cancel := context.WithCancel(context.Background())
	a.mu.Lock()
	a.turnCtx, a.cancel = ctx, cancel
	a.liveMsg = false
	a.liveThink = false
	a.liveThinkCount = 0
	a.liveMsgQueue = nil
	a.liveTools = map[string]bool{}
	sid := a.sessionID
	a.mu.Unlock()
	go func() {
		defer cancel()
		var res struct {
			StopReason string `json:"stopReason"`
		}
		kind := a.kind
		if kind == "" {
			kind = KindDSH
		}
		err := a.call(ctx, "session/prompt", map[string]any{"sessionId": sid, "prompt": []map[string]any{{"type": "text", "text": SkillPrompt(kind, m.Skills, PromptWithAttachments(m))}}}, &res)
		a.flush()
		if err != nil && !errors.Is(err, context.Canceled) {
			a.emit(ev(EvError, "message", err.Error()))
		}
		a.emit(ev(EvTurnEnd, "stopReason", res.StopReason))
	}()
	return nil
}

/** Interrupt：发送 session/cancel 通知 */
func (a *acpProc) Interrupt() error {
	a.mu.Lock()
	sid := a.sessionID
	a.mu.Unlock()
	return a.notify("session/cancel", map[string]any{"sessionId": sid})
}

/** chunkText：内容块中的文本 */
func chunkText(raw json.RawMessage) string {
	var c struct {
		Type string `json:"type"`
		Text string `json:"text"`
	}
	json.Unmarshal(raw, &c)
	return c.Text
}

/** toolContentText：工具输出内容数组中的文本 */
func toolContentText(raw json.RawMessage) string {
	var items []struct {
		Type    string `json:"type"`
		Path    string `json:"path"`
		Content struct {
			Type string `json:"type"`
			Text string `json:"text"`
		} `json:"content"`
	}
	if json.Unmarshal(raw, &items) != nil {
		return ""
	}
	var b strings.Builder
	for _, it := range items {
		switch it.Type {
		case "content":
			b.WriteString(it.Content.Text)
		case "diff":
			b.WriteString("修改 " + it.Path)
		}
		b.WriteByte('\n')
	}
	return strings.TrimSpace(b.String())
}

/** acpToolPaths：从 locations 与参数中提取工具涉及的文件路径（用于改动前记录原文） */
func acpToolPaths(locs []struct {
	Path string `json:"path"`
}, input map[string]any) []string {
	seen := map[string]bool{}
	var out []string
	add := func(p string) {
		p = strings.TrimSpace(p)
		if p != "" && !seen[p] {
			seen[p] = true
			out = append(out, p)
		}
	}
	for _, l := range locs {
		add(l.Path)
	}
	for _, key := range []string{"path", "file_path", "filePath", "target_file", "targetFile", "filename"} {
		if s, ok := input[key].(string); ok {
			add(s)
		}
	}
	if ps, ok := input["paths"].([]any); ok {
		for _, item := range ps {
			if s, ok := item.(string); ok {
				add(s)
			}
		}
	}
	return out
}

/** acpToolKind：类别未标明但参数带命令或写文件特征时归类，确保实时展示与差异记录准确 */
func acpToolKind(k string, input map[string]any, title string) string {
	kind := acpKind(k)
	if kind == "other" {
		if c, _ := input["command"].(string); c != "" {
			return "command"
		}
		lower := strings.ToLower(title)
		if strings.Contains(lower, "write") || strings.Contains(lower, "edit") || strings.Contains(lower, "replace") || strings.Contains(lower, "patch") ||
			input["old_str"] != nil || input["new_str"] != nil || input["old_string"] != nil || input["new_string"] != nil || input["content"] != nil || input["patch"] != nil || input["edits"] != nil {
			return "edit"
		}
		if strings.Contains(lower, "read") || strings.Contains(lower, "view") {
			return "read"
		}
		if strings.Contains(lower, "search") || strings.Contains(lower, "grep") || strings.Contains(lower, "find") {
			return "search"
		}
		if strings.Contains(lower, "bash") || strings.Contains(lower, "shell") || strings.Contains(lower, "exec") {
			return "command"
		}
	}
	return kind
}

/** acpSummary：一行摘要，执行命令时显示完整命令 */
func acpSummary(title string, input map[string]any) string {
	if c, _ := input["command"].(string); c != "" {
		return c
	}
	return title
}

/** acpKind：ACP 工具类别映射为统一类别 */
func acpKind(k string) string {
	switch k {
	case "execute":
		return "command"
	case "read":
		return "read"
	case "edit", "delete", "move":
		return "edit"
	case "search":
		return "search"
	case "fetch":
		return "web"
	}
	return "other"
}
