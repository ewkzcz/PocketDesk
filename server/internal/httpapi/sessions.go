/**
 * 会话接口：列表、新建（Agent 或终端）、修改、事件补拉、发送消息、打断、重试、改动、审批、模型与历史会话。
 */
package httpapi

import (
	"errors"
	"net/http"
	"os"
	"path/filepath"
	"strconv"
	"strings"

	"github.com/ewkzcz/pocketdesk/server/internal/agent"
	"github.com/ewkzcz/pocketdesk/server/internal/ccswitch"
	"github.com/ewkzcz/pocketdesk/server/internal/session"
	"github.com/ewkzcz/pocketdesk/server/internal/store"
	"github.com/ewkzcz/pocketdesk/server/internal/terminal"
	"github.com/ewkzcz/pocketdesk/server/internal/workspace"
)

/** listSessions：全部会话，置顶优先 */
func (s *Server) listSessions(w http.ResponseWriter, r *http.Request) {
	list, err := s.Store.Sessions(r.Context())
	if err != nil {
		writeErr(w, r, err)
		return
	}
	writeJSON(w, 200, list)
}

/**
 * createSession：新建会话
 *
 * 处理流程：
 * 1、终端类型交给终端管理器
 * 2、Agent 类型交给会话管理器，带旧会话 ID 时用于续聊
 * 3、记录审计
 */
func (s *Server) createSession(w http.ResponseWriter, r *http.Request) {
	var in struct {
		Kind           string `json:"kind"`
		WorkspaceID    string `json:"workspaceId"`
		Cwd            string `json:"cwd"`
		Model          string `json:"model"`
		AgentSessionID string `json:"agentSessionId"`
		Cols           int    `json:"cols"`
		Rows           int    `json:"rows"`
		Command        string `json:"command"`
		AutoApprove    *bool  `json:"autoApprove"`
		Instruction    string `json:"instruction"`
		Preset         string `json:"preset"`
		Title          string `json:"title"`
	}
	if err := readJSON(r, &in); err != nil {
		writeErr(w, r, err)
		return
	}
	var sess store.Session
	var err error
	// 1、终端或纯 AI 对话
	if in.Kind == terminal.Kind {
		sess, err = s.Terms.Create(r.Context(), terminal.Options{WorkspaceID: in.WorkspaceID, Cwd: in.Cwd, Cols: in.Cols, Rows: in.Rows, Command: in.Command})
	} else if in.Kind == KindAIChat {
		sess, err = s.createAIChatSession(r.Context(), in.Title, in.Instruction)
	} else {
		// 2、Agent：未显式传入 autoApprove 时读取 AI 身份设置（默认完全权限免审批）
		autoApprove := true
		if in.AutoApprove != nil {
			autoApprove = *in.AutoApprove
		} else if v, ok := s.Cfg.Get().AutoApprove[in.Kind]; ok {
			autoApprove = v
		}
		sess, err = s.Sessions.CreateWith(r.Context(), session.NewSession{Kind: in.Kind, WorkspaceID: in.WorkspaceID, Cwd: in.Cwd, Model: in.Model, AutoApprove: autoApprove, Instruction: in.Instruction, Preset: in.Preset})
		if err == nil && in.Title != "" {
			sess, err = s.Store.UpdateSession(r.Context(), sess.ID, store.SessionPatch{Title: &in.Title})
		}
		if err == nil && in.AgentSessionID != "" {
			sess, err = s.Store.UpdateSession(r.Context(), sess.ID, store.SessionPatch{AgentSessionID: &in.AgentSessionID})
		}
	}
	if err != nil {
		writeErr(w, r, err)
		return
	}
	// 3、审计
	s.audit(r, "session.create", map[string]any{"id": sess.ID, "kind": sess.Kind, "ws": sess.WorkspaceID, "cwd": sess.Cwd, "command": in.Command})
	s.Hub.PublishGlobal("session.created", sess)
	writeJSON(w, 201, sess)
}

/** getSession：单个会话 */
func (s *Server) getSession(w http.ResponseWriter, r *http.Request) {
	sess, err := s.Store.Session(r.Context(), r.PathValue("id"))
	if err != nil {
		writeErr(w, r, err)
		return
	}
	writeJSON(w, 200, sess)
}

/** patchSession：改名、置顶、切换模型或目录 */
func (s *Server) patchSession(w http.ResponseWriter, r *http.Request) {
	var p session.Patch
	if err := readJSON(r, &p); err != nil {
		writeErr(w, r, err)
		return
	}
	id := r.PathValue("id")
	var sess store.Session
	var err error
	if id == AssistantID {
		sess, err = s.Store.UpdateSession(r.Context(), id, store.SessionPatch{Pinned: p.Pinned})
	} else if cur, e2 := s.Store.Session(r.Context(), id); e2 == nil && cur.Kind == KindAIChat {
		sess, err = s.patchAIChatSession(r.Context(), id, p)
	} else {
		sess, err = s.Sessions.Update(r.Context(), id, p)
	}
	if err != nil {
		writeErr(w, r, err)
		return
	}
	s.Hub.PublishGlobal("session.updated", sess)
	writeJSON(w, 200, sess)
}

/** deleteSession：结束终端会话（Agent 会话只在手机上删除记录，电脑上保留） */
func (s *Server) deleteSession(w http.ResponseWriter, r *http.Request) {
	sess, err := s.Store.Session(r.Context(), r.PathValue("id"))
	if err != nil {
		writeErr(w, r, err)
		return
	}
	if sess.Kind != terminal.Kind {
		writeErr(w, r, errf(400, "not_terminal", "只能结束终端会话"))
		return
	}
	if err := s.Terms.Close(sess.ID); err != nil && err != terminal.ErrNotFound {
		writeErr(w, r, err)
		return
	}
	s.audit(r, "terminal.close", map[string]string{"id": sess.ID})
	writeJSON(w, 200, map[string]bool{"ok": true})
}

/** events：按序号补拉（after）或向前加载（before） */
func (s *Server) events(w http.ResponseWriter, r *http.Request) {
	q := r.URL.Query()
	limit, _ := strconv.Atoi(q.Get("limit"))
	id := r.PathValue("id")
	if _, err := s.Store.Session(r.Context(), id); err != nil {
		writeErr(w, r, err)
		return
	}
	var evs []store.Event
	var err error
	if b := q.Get("before"); b != "" {
		before, _ := strconv.ParseInt(b, 10, 64)
		evs, err = s.Store.EventsBefore(r.Context(), id, before, limit)
	} else {
		after, _ := strconv.ParseInt(q.Get("after"), 10, 64)
		evs, err = s.Store.EventsAfter(r.Context(), id, after, limit)
	}
	if err != nil {
		writeErr(w, r, err)
		return
	}
	writeJSON(w, 200, evs)
}

/** deleteSessionEvents：删除会话中的指定消息事件列表 */
func (s *Server) deleteSessionEvents(w http.ResponseWriter, r *http.Request) {
	id := r.PathValue("id")
	if _, err := s.Store.Session(r.Context(), id); err != nil {
		writeErr(w, r, err)
		return
	}
	var in struct {
		Seqs []int64 `json:"seqs"`
	}
	if err := readJSON(r, &in); err != nil {
		writeErr(w, r, err)
		return
	}
	if len(in.Seqs) > 0 {
		if err := s.Store.DeleteSessionEvents(r.Context(), id, in.Seqs); err != nil {
			writeErr(w, r, err)
			return
		}
		s.Hub.PublishGlobal("session.events_deleted", map[string]any{"session": id, "seqs": in.Seqs})
	}
	writeJSON(w, 200, map[string]bool{"ok": true})
}

/** hideSession：删除会话记录（电脑和手机都隐藏，电脑上的 Agent 会话记录保留） */
func (s *Server) hideSession(w http.ResponseWriter, r *http.Request) {
	id := r.PathValue("id")
	if err := s.Store.HideSession(r.Context(), id); err != nil {
		writeErr(w, r, err)
		return
	}
	s.Hub.PublishGlobal("session.hidden", map[string]string{"id": id})
	s.audit(r, "session.hide", map[string]string{"id": id})
	writeJSON(w, 200, map[string]bool{"ok": true})
}

/** unhideSession：重新显示之前删除的会话（例如重新打开文件传输助手） */
func (s *Server) unhideSession(w http.ResponseWriter, r *http.Request) {
	sess, err := s.Store.UnhideSession(r.Context(), r.PathValue("id"))
	if err != nil {
		writeErr(w, r, err)
		return
	}
	s.Hub.PublishGlobal("session.updated", sess)
	writeJSON(w, 200, sess)
}

/** sendMessage：发送消息（含附件路径），提示词写入审计 */
func (s *Server) sendMessage(w http.ResponseWriter, r *http.Request) {
	var in session.Input
	if err := readJSON(r, &in); err != nil {
		writeErr(w, r, err)
		return
	}
	id := r.PathValue("id")
	if sess, e2 := s.Store.Session(r.Context(), id); e2 == nil && sess.Kind == KindAIChat {
		if err := s.sendAIChatMessage(r.Context(), sess, in); err != nil {
			writeErr(w, r, err)
			return
		}
		s.audit(r, "message.send", map[string]any{"session": id, "text": in.Text})
		writeJSON(w, 202, map[string]bool{"ok": true})
		return
	}
	// 只接受 skill 说明文件，避免把任意文件当作 skill 交给 Agent
	skills := in.Skills[:0]
	for _, sk := range in.Skills {
		if filepath.Base(sk.Path) == "SKILL.md" && filepath.IsAbs(sk.Path) && sk.Name != "" {
			skills = append(skills, sk)
		}
	}
	in.Skills = skills
	if err := s.Sessions.Send(r.Context(), id, in); err != nil {
		writeErr(w, r, err)
		return
	}
	s.audit(r, "message.send", map[string]any{"session": id, "text": in.Text, "attachments": in.Attachments})
	writeJSON(w, 202, map[string]bool{"ok": true})
}

/** interrupt：打断 */
func (s *Server) interrupt(w http.ResponseWriter, r *http.Request) {
	id := r.PathValue("id")
	if sess, err := s.Store.Session(r.Context(), id); err == nil && sess.Kind == KindAIChat {
		if err := s.interruptAIChat(id); err != nil {
			writeErr(w, r, err)
			return
		}
		s.audit(r, "session.interrupt", map[string]string{"session": id})
		writeJSON(w, 200, map[string]bool{"ok": true})
		return
	}
	if err := s.Sessions.Interrupt(r.Context(), id); err != nil {
		writeErr(w, r, err)
		return
	}
	s.audit(r, "session.interrupt", map[string]string{"session": id})
	writeJSON(w, 200, map[string]bool{"ok": true})
}

func (s *Server) editQueued(w http.ResponseWriter, r *http.Request) {
	id, cid := r.PathValue("id"), r.PathValue("clientId")
	var in struct {
		Text string `json:"text"`
	}
	if err := readJSON(r, &in); err != nil {
		writeErr(w, r, err)
		return
	}
	if strings.TrimSpace(in.Text) == "" {
		writeErr(w, r, errf(400, "bad_request", "内容不能为空"))
		return
	}
	if err := s.Sessions.EditQueued(r.Context(), id, cid, in.Text); err != nil {
		if errors.Is(err, session.ErrQueueNotFound) {
			writeErr(w, r, errf(404, "not_found", err.Error()))
			return
		}
		writeErr(w, r, err)
		return
	}
	s.audit(r, "queue.edit", map[string]string{"session": id, "clientId": cid})
	writeJSON(w, 200, map[string]bool{"ok": true})
}

func (s *Server) cancelQueued(w http.ResponseWriter, r *http.Request) {
	id, cid := r.PathValue("id"), r.PathValue("clientId")
	if err := s.Sessions.CancelQueued(r.Context(), id, cid); err != nil {
		if errors.Is(err, session.ErrQueueNotFound) {
			writeErr(w, r, errf(404, "not_found", err.Error()))
			return
		}
		writeErr(w, r, err)
		return
	}
	s.audit(r, "queue.cancel", map[string]string{"session": id, "clientId": cid})
	writeJSON(w, 200, map[string]bool{"ok": true})
}

func (s *Server) forceQueued(w http.ResponseWriter, r *http.Request) {
	id, cid := r.PathValue("id"), r.PathValue("clientId")
	if err := s.Sessions.ForceQueued(r.Context(), id, cid); err != nil {
		if errors.Is(err, session.ErrQueueNotFound) {
			writeErr(w, r, errf(404, "not_found", err.Error()))
			return
		}
		writeErr(w, r, err)
		return
	}
	s.audit(r, "queue.force", map[string]string{"session": id, "clientId": cid})
	writeJSON(w, 200, map[string]bool{"ok": true})
}

/** retry：重试上一条 */
func (s *Server) retry(w http.ResponseWriter, r *http.Request) {
	id := r.PathValue("id")
	if sess, err := s.Store.Session(r.Context(), id); err == nil && sess.Kind == KindAIChat {
		if err := s.retryAIChat(r.Context(), sess); err != nil {
			writeErr(w, r, err)
			return
		}
		writeJSON(w, 202, map[string]bool{"ok": true})
		return
	}
	if err := s.Sessions.Retry(r.Context(), id); err != nil {
		writeErr(w, r, err)
		return
	}
	writeJSON(w, 202, map[string]bool{"ok": true})
}

/** diff：累计改动清单或单个文件差异 */
func (s *Server) diff(w http.ResponseWriter, r *http.Request) {
	p := r.URL.Query().Get("path")
	res, err := s.Sessions.Diff(r.Context(), r.PathValue("id"), p, r.URL.Query().Get("ref"))
	if err != nil {
		writeErr(w, r, err)
		return
	}
	if text, ok := res.(string); ok {
		writeJSON(w, 200, map[string]string{"path": p, "diff": text})
		return
	}
	writeJSON(w, 200, res)
}

/** review：返回累计改动与按轮次拆分的改动清单 */
func (s *Server) review(w http.ResponseWriter, r *http.Request) {
	res, err := s.Sessions.ReviewData(r.Context(), r.PathValue("id"))
	if err != nil {
		writeErr(w, r, err)
		return
	}
	writeJSON(w, 200, res)
}

/** diffDetail：返回单个改动文件的差异以及改动前后全文 */
func (s *Server) diffDetail(w http.ResponseWriter, r *http.Request) {
	q := r.URL.Query()
	res, err := s.Sessions.DiffDetail(r.Context(), r.PathValue("id"), q.Get("path"), q.Get("ref"))
	if err != nil {
		writeErr(w, r, err)
		return
	}
	writeJSON(w, 200, res)
}

/** sessionInspector：返回 Claude 桌面端风格的右侧检查器数据（环境、上下文分布、连接器、改动摘要） */
func (s *Server) sessionInspector(w http.ResponseWriter, r *http.Request) {
	ctx, id := r.Context(), r.PathValue("id")
	data, err := s.Sessions.Inspector(ctx, id)
	if err != nil {
		writeErr(w, r, err)
		return
	}
	type connectorItem struct {
		Name      string `json:"name"`
		Kind      string `json:"kind"`
		Detail    string `json:"detail"`
		Connected bool   `json:"connected"`
	}
	connectors := []connectorItem{}
	for _, srv := range data.Context.MCPServers {
		connectors = append(connectors, connectorItem{
			Name:      srv.Name,
			Kind:      "mcp",
			Detail:    srv.Source,
			Connected: true,
		})
	}
	if sess, e := s.Store.Session(ctx, id); e == nil && agent.Supported(sess.Kind) && ccswitch.Available() {
		if list, err := ccswitch.List(ctx, sess.Kind); err == nil {
			for _, p := range list {
				if (sess.Provider != "" && p.ID == sess.Provider) || (sess.Provider == "" && p.Current) {
					connectors = append(connectors, connectorItem{
						Name:      p.Name,
						Kind:      "provider",
						Detail:    "CC Switch",
						Connected: true,
					})
					break
				}
			}
		}
	}
	connectedCount := 0
	for _, c := range connectors {
		if c.Connected {
			connectedCount++
		}
	}
	writeJSON(w, 200, map[string]any{
		"environment": data.Environment,
		"context":     data.Context,
		"changes":     data.Changes,
		"connectors": map[string]any{
			"count": connectedCount,
			"items": connectors,
		},
	})
}

/** decide：审批 */
func (s *Server) decide(w http.ResponseWriter, r *http.Request) {
	var in struct {
		Action string `json:"action"`
	}
	if err := readJSON(r, &in); err != nil {
		writeErr(w, r, err)
		return
	}
	if err := s.Sessions.Decide(r.Context(), r.PathValue("id"), in.Action, deviceOf(r).ID); err != nil {
		writeErr(w, r, err)
		return
	}
	s.audit(r, "approval.decide", map[string]string{"id": r.PathValue("id"), "action": in.Action})
	writeJSON(w, 200, map[string]bool{"ok": true})
}

/** claudeAliases：Claude Code 自带的模型别名，没有配置模型列表时使用 */
var claudeAliases = []string{"opus", "sonnet", "haiku", "fable"}

/**
 * models：某 Agent 可选模型
 *
 * 处理流程：
 * 1、配置或 Agent 实时查询的列表；Claude Code 没有列表时用自带的别名
 * 2、把所选供应商（未选时为 CC Switch 当前供应商）配置里的模型排在前面
 */
func (s *Server) models(w http.ResponseWriter, r *http.Request) {
	kind := r.PathValue("kind")
	// 1、列表
	list := s.Sessions.Models(r.Context(), kind)
	if len(list) == 0 && kind == agent.KindClaude {
		list = claudeAliases
	}
	// 2、供应商
	pid := r.URL.Query().Get("provider")
	if pid == "" && ccswitch.Available() && agent.Supported(kind) {
		if all, err := ccswitch.List(r.Context(), kind); err == nil {
			for _, p := range all {
				if p.Current {
					pid = p.ID
				}
			}
		}
	}
	if pid != "" {
		if p, err := ccswitch.Get(r.Context(), kind, pid); err == nil {
			seen := map[string]bool{}
			out := []string{}
			for _, m := range append(append([]string{}, p.Models...), list...) {
				if !seen[m] {
					seen[m] = true
					out = append(out, m)
				}
			}
			list = out
		}
	}
	writeJSON(w, 200, list)
}

/**
 * history：电脑上某目录已有的 Agent 会话（/resume）
 *
 * 处理流程：
 * 1、解析工作区与目录为绝对路径
 * 2、扫描当前用户的会话记录
 */
func (s *Server) history(w http.ResponseWriter, r *http.Request) {
	q := r.URL.Query()
	// 1、目录
	ws, err := s.Store.Workspace(r.Context(), q.Get("workspaceId"))
	if err != nil {
		writeErr(w, r, err)
		return
	}
	cwd, err := workspace.Resolve(ws.RootPath, q.Get("cwd"))
	if err != nil {
		writeErr(w, r, err)
		return
	}
	// 2、扫描
	home, _ := os.UserHomeDir()
	writeJSON(w, 200, agent.ListHistory(r.PathValue("kind"), home, cwd, 30))
}
