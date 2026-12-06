/**
 * 纯 AI 多轮对话：不经过本地 Agent 工具链，直接调用「AI 配置」里的模型接口进行流式多轮对话。
 */
package httpapi

import (
	"context"
	"encoding/json"
	"errors"
	"net/url"
	"strings"
	"sync"
	"time"
	"unicode/utf8"

	"github.com/ewkzcz/pocketdesk/server/internal/config"
	"github.com/ewkzcz/pocketdesk/server/internal/hub"
	"github.com/ewkzcz/pocketdesk/server/internal/idem"
	"github.com/ewkzcz/pocketdesk/server/internal/security"
	"github.com/ewkzcz/pocketdesk/server/internal/session"
	"github.com/ewkzcz/pocketdesk/server/internal/store"
)

/** KindAIChat：纯 AI 多轮对话会话类型 */
const KindAIChat = "ai"

const aiChatTitle = "AI 对话"

type aiChatRun struct {
	cancel context.CancelFunc
	last   string
}

type aiChatState struct {
	mu     sync.Mutex
	runs   map[string]*aiChatRun
	last   map[string]string
	recent *idem.Recent
}

func (s *Server) aiState() *aiChatState {
	s.aiOnce.Do(func() {
		s.aiChat = &aiChatState{
			runs:   map[string]*aiChatRun{},
			last:   map[string]string{},
			recent: idem.New(1000, 30*time.Minute),
		}
	})
	return s.aiChat
}

func (s *Server) aiEmit(ctx context.Context, id, typ string, data map[string]any) error {
	ctx = context.WithoutCancel(ctx)
	_, err := s.Store.AppendEventThen(ctx, id, typ, data, func(e store.Event) {
		if s.Hub != nil {
			s.Hub.Publish(hub.Message{Session: id, Seq: e.Seq, Type: e.Type, Data: e.Data, CreatedAt: e.CreatedAt})
		}
	})
	if err != nil {
		return err
	}
	if pv, ok := aiPreviewFor(typ, data); ok {
		s.Store.UpdateSession(ctx, id, store.SessionPatch{Preview: &pv})
	}
	return nil
}

func aiPreviewFor(typ string, data map[string]any) (string, bool) {
	str := func(k string) string { v, _ := data[k].(string); return v }
	switch typ {
	case "msg.user":
		return "你：" + aiSnippet(str("text"), 60), true
	case "msg.done":
		if t := str("text"); t != "" {
			return aiSnippet(t, 60), true
		}
	case "error":
		return "出错：" + aiSnippet(str("message"), 50), true
	}
	return "", false
}

func aiSnippet(s string, n int) string {
	s = strings.Join(strings.Fields(s), " ")
	if utf8.RuneCountInString(s) <= n {
		return s
	}
	r := []rune(s)
	return string(r[:n]) + "…"
}

func (s *Server) createAIChatSession(ctx context.Context, title, instruction string) (store.Session, error) {
	t := strings.TrimSpace(title)
	if t == "" {
		t = aiChatTitle
	}
	sess, err := s.Store.CreateSession(ctx, store.Session{
		ID:          security.NewID(),
		Kind:        KindAIChat,
		Title:       t,
		State:       session.StateIdle,
		Instruction: strings.TrimSpace(instruction),
	})
	if err != nil {
		return sess, err
	}
	_ = s.aiEmit(ctx, sess.ID, "state", map[string]any{"state": session.StateIdle})
	return s.Store.Session(ctx, sess.ID)
}

func (s *Server) patchAIChatSession(ctx context.Context, id string, p session.Patch) (store.Session, error) {
	var patch store.SessionPatch
	if p.Title != nil {
		patch.Title = p.Title
	}
	if p.Pinned != nil {
		patch.Pinned = p.Pinned
	}
	if p.Muted != nil {
		patch.Muted = p.Muted
	}
	return s.Store.UpdateSession(ctx, id, patch)
}

func (s *Server) sendAIChatMessage(ctx context.Context, sess store.Session, in session.Input) error {
	text := strings.TrimSpace(in.Text)
	if text == "" {
		return errf(400, "empty_message", "消息不能为空")
	}
	cfg := s.Cfg.Get().DocumentAI
	endpoint, ok := documentAIEndpoint(cfg.Endpoint)
	if !ok || strings.TrimSpace(cfg.Model) == "" {
		return errf(503, "document_ai_not_configured", "请先完成 AI 配置")
	}
	st := s.aiState()
	st.mu.Lock()
	if in.ClientID != "" && st.recent.Has(sess.ID+"\x00"+in.ClientID) {
		st.mu.Unlock()
		return nil
	}
	if st.runs[sess.ID] != nil {
		st.mu.Unlock()
		return errf(409, "busy", "会话正在执行")
	}
	runCtx, cancel := context.WithCancel(context.Background())
	st.runs[sess.ID] = &aiChatRun{cancel: cancel, last: text}
	st.last[sess.ID] = text
	st.mu.Unlock()

	ctx = context.WithoutCancel(ctx)
	if sess.Title == "" || sess.Title == aiChatTitle {
		nextTitle := aiChatTitle + " · " + aiSnippet(text, 16)
		if updated, err := s.Store.UpdateSession(ctx, sess.ID, store.SessionPatch{Title: &nextTitle}); err == nil {
			sess = updated
			if s.Hub != nil {
				s.Hub.PublishGlobal("session.updated", sess)
			}
		}
	}
	if err := s.aiEmit(ctx, sess.ID, "msg.user", map[string]any{"text": text, "clientId": in.ClientID}); err != nil {
		st.finishRun(sess.ID)
		cancel()
		return err
	}
	if in.ClientID != "" {
		st.mu.Lock()
		st.recent.Add(sess.ID + "\x00" + in.ClientID)
		st.mu.Unlock()
	}
	history, err := s.aiHistory(ctx, sess.ID)
	if err != nil {
		st.finishRun(sess.ID)
		cancel()
		return err
	}
	go s.runAIChatTurn(runCtx, sess.ID, endpoint, cfg, history, text, sess.Instruction)
	return nil
}

func (s *Server) retryAIChat(ctx context.Context, sess store.Session) error {
	cfg := s.Cfg.Get().DocumentAI
	endpoint, ok := documentAIEndpoint(cfg.Endpoint)
	if !ok || strings.TrimSpace(cfg.Model) == "" {
		return errf(503, "document_ai_not_configured", "请先完成 AI 配置")
	}
	st := s.aiState()
	st.mu.Lock()
	if st.runs[sess.ID] != nil {
		st.mu.Unlock()
		return errf(409, "busy", "会话正在执行")
	}
	last := st.last[sess.ID]
	st.mu.Unlock()
	if last == "" {
		var err error
		last, err = s.lastAIUserMessage(ctx, sess.ID)
		if err != nil || last == "" {
			return errf(400, "nothing_to_retry", "没有可重试的消息")
		}
	}
	st.mu.Lock()
	if st.runs[sess.ID] != nil {
		st.mu.Unlock()
		return errf(409, "busy", "会话正在执行")
	}
	runCtx, cancel := context.WithCancel(context.Background())
	st.runs[sess.ID] = &aiChatRun{cancel: cancel, last: last}
	st.mu.Unlock()

	history, err := s.aiHistory(ctx, sess.ID)
	if err != nil {
		st.finishRun(sess.ID)
		cancel()
		return err
	}
	go s.runAIChatTurn(runCtx, sess.ID, endpoint, cfg, history, last, sess.Instruction)
	return nil
}

func (s *Server) interruptAIChat(id string) error {
	st := s.aiState()
	st.mu.Lock()
	run := st.runs[id]
	st.mu.Unlock()
	if run != nil {
		run.cancel()
	}
	return nil
}

func (st *aiChatState) finishRun(id string) {
	st.mu.Lock()
	delete(st.runs, id)
	st.mu.Unlock()
}

func (s *Server) lastAIUserMessage(ctx context.Context, id string) (string, error) {
	evs, err := s.Store.ChatTurnsBefore(ctx, id, 20)
	if err != nil {
		return "", err
	}
	for i := len(evs) - 1; i >= 0; i-- {
		if evs[i].Type == "msg.user" {
			var d struct {
				Text string `json:"text"`
			}
			if json.Unmarshal(evs[i].Data, &d) == nil && strings.TrimSpace(d.Text) != "" {
				return strings.TrimSpace(d.Text), nil
			}
		}
	}
	return "", nil
}

// aiHistory：提取最近几轮纯文本对话上下文（去掉最新一条未回答的 user 消息，避免重复发送）
func (s *Server) aiHistory(ctx context.Context, id string) ([]modelMessage, error) {
	// 1、只取最近的用户消息和回答完成事件，避免流式增量占满查询范围
	limit := s.Cfg.Get().DocumentAI.ContextTurns
	if limit <= 0 {
		limit = config.DefaultContextTurns
	}
	if limit > config.MaxContextTurns {
		limit = config.MaxContextTurns
	}
	evs, err := s.Store.ChatTurnsBefore(ctx, id, limit*2+2)
	if err != nil {
		return nil, err
	}
	// 2、把事件整理成完整的问答对
	type pair struct {
		q, a string
	}
	var pairs []pair
	var pendingQ string
	for _, e := range evs {
		switch e.Type {
		case "msg.user":
			var d struct {
				Text string `json:"text"`
			}
			if json.Unmarshal(e.Data, &d) == nil {
				pendingQ = strings.TrimSpace(d.Text)
			}
		case "msg.done":
			var d struct {
				Text string `json:"text"`
			}
			if json.Unmarshal(e.Data, &d) == nil && pendingQ != "" && strings.TrimSpace(d.Text) != "" {
				pairs = append(pairs, pair{q: pendingQ, a: strings.TrimSpace(d.Text)})
				pendingQ = ""
			}
		}
	}
	// 3、只保留最近 limit 轮，再按字节预算兜底
	if len(pairs) > limit {
		pairs = pairs[len(pairs)-limit:]
	}
	first := len(pairs)
	for remaining := 64 << 10; first > 0; {
		p := pairs[first-1]
		remaining -= len(p.q) + len(p.a)
		if remaining < 0 {
			break
		}
		first--
	}
	var out []modelMessage
	for _, p := range pairs[first:] {
		out = append(out, modelMessage{Role: "user", Content: p.q}, modelMessage{Role: "assistant", Content: p.a})
	}
	return out, nil
}

func (s *Server) runAIChatTurn(ctx context.Context, id string, endpoint *url.URL, cfg config.DocumentAI, history []modelMessage, question, instruction string) {
	defer s.aiState().finishRun(id)

	setState := func(st string) {
		bg := context.Background()
		_, _ = s.Store.UpdateSession(bg, id, store.SessionPatch{State: &st})
		_ = s.aiEmit(bg, id, "state", map[string]any{"state": st})
	}
	setState(session.StateRunning)

	msgID := security.NewID()
	thinkID := msgID + "-t"
	messages := append(append([]modelMessage{}, history...), modelMessage{Role: "user", Content: question})
	const defaultInstructions = "You are a helpful AI assistant. Answer in the language of the user. Keep responses clear and accurate."
	instructions := strings.TrimSpace(instruction)
	if instructions == "" {
		instructions = defaultInstructions
	}

	var mu sync.Mutex
	var thinkBuf, answerBuf strings.Builder
	var thinkStarted, thinkDone, answerStarted bool
	var lastFlush time.Time

	flushLocked := func(force bool) {
		firstThink := thinkBuf.Len() > 0 && !thinkStarted
		firstAnswer := answerBuf.Len() > 0 && !answerStarted
		if !force && !firstThink && !firstAnswer && !lastFlush.IsZero() && time.Since(lastFlush) < 16*time.Millisecond && thinkBuf.Len()+answerBuf.Len() < 512 {
			return
		}
		if thinkBuf.Len() > 0 {
			thinkStarted = true
			_ = s.aiEmit(ctx, id, "thinking", map[string]any{"id": thinkID, "text": thinkBuf.String(), "delta": true})
			thinkBuf.Reset()
		}
		if answerBuf.Len() > 0 {
			answerStarted = true
			if thinkStarted && !thinkDone {
				thinkDone = true
				_ = s.aiEmit(ctx, id, "thinking", map[string]any{"id": thinkID, "done": true})
			}
			_ = s.aiEmit(ctx, id, "msg.delta", map[string]any{"id": msgID, "text": answerBuf.String()})
			answerBuf.Reset()
		}
		lastFlush = time.Now()
	}

	answer, reasoning, err := callConfiguredModel(ctx, endpoint, cfg, instructions, messages, func(kind string, value any) error {
		sDelta, _ := value.(string)
		if sDelta == "" {
			return nil
		}
		mu.Lock()
		defer mu.Unlock()
		if kind == "reasoning" {
			thinkBuf.WriteString(sDelta)
		} else if kind == "answer" {
			answerBuf.WriteString(sDelta)
		}
		flushLocked(false)
		return nil
	})

	mu.Lock()
	flushLocked(true)
	mu.Unlock()

	bg := context.Background()
	if err != nil {
		if errors.Is(err, context.Canceled) || ctx.Err() != nil {
			_ = s.aiEmit(bg, id, "system", map[string]any{"text": "已打断"})
			setState(session.StateIdle)
			return
		}
		msg := err.Error()
		var ae *apiError
		if errors.As(err, &ae) {
			msg = ae.Message
		}
		_ = s.aiEmit(bg, id, "error", map[string]any{"message": msg, "retryable": true})
		setState(session.StateIdle)
		return
	}

	if reasoning != "" && !thinkStarted {
		_ = s.aiEmit(bg, id, "thinking", map[string]any{"id": thinkID, "text": reasoning})
		_ = s.aiEmit(bg, id, "thinking", map[string]any{"id": thinkID, "done": true})
	} else if thinkStarted && !thinkDone {
		_ = s.aiEmit(bg, id, "thinking", map[string]any{"id": thinkID, "done": true})
	}
	_ = s.aiEmit(bg, id, "msg.done", map[string]any{"id": msgID, "text": answer})
	setState(session.StateIdle)
}
