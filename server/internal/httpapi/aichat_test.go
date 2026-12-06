package httpapi

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/ewkzcz/pocketdesk/server/internal/config"
	"github.com/ewkzcz/pocketdesk/server/internal/hub"
	"github.com/ewkzcz/pocketdesk/server/internal/store"
)

func newTestServer(t *testing.T) *Server {
	t.Helper()
	dir := t.TempDir()
	cfg, err := config.Open(filepath.Join(dir, "config.json"))
	if err != nil {
		t.Fatal(err)
	}
	st, err := store.Open(filepath.Join(dir, "test.db"))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = st.Close() })
	return &Server{
		Cfg:      cfg,
		Store:    st,
		Hub:      hub.New(),
		AdminKey: "test-admin-key-0123456789abcdef0123456789",
	}
}

func adminReq(t *testing.T, h http.Handler, method, path string, body any) *httptest.ResponseRecorder {
	t.Helper()
	var buf bytes.Buffer
	if body != nil {
		if err := json.NewEncoder(&buf).Encode(body); err != nil {
			t.Fatal(err)
		}
	}
	req := httptest.NewRequest(method, "http://127.0.0.1"+path, &buf)
	req.RemoteAddr = "127.0.0.1:12345"
	req.Header.Set("X-PD-Key", "test-admin-key-0123456789abcdef0123456789")
	if body != nil {
		req.Header.Set("Content-Type", "application/json")
	}
	rec := httptest.NewRecorder()
	h.ServeHTTP(rec, req)
	return rec
}

func TestAIChatMultiTurnAndInterrupt(t *testing.T) {
	s := newTestServer(t)
	h := s.AdminHandler()

	// 1、创建纯 AI 对话（无需工作区或 Agent）
	rec := adminReq(t, h, "POST", "/admin/p/api/sessions", map[string]any{"kind": KindAIChat})
	if rec.Code != 201 {
		t.Fatalf("create status = %d body = %s", rec.Code, rec.Body.String())
	}
	var sess store.Session
	if err := json.Unmarshal(rec.Body.Bytes(), &sess); err != nil {
		t.Fatal(err)
	}
	if sess.Kind != KindAIChat || sess.Title != aiChatTitle {
		t.Fatalf("unexpected session: %+v", sess)
	}

	// 2、未配置 AI 时发送返回 503 + document_ai_not_configured
	rec = adminReq(t, h, "POST", "/admin/p/api/sessions/"+sess.ID+"/messages", map[string]any{"text": "你好"})
	if rec.Code != 503 || !strings.Contains(rec.Body.String(), "document_ai_not_configured") {
		t.Fatalf("expected 503 unconfigured, got %d %s", rec.Code, rec.Body.String())
	}

	// 3、启动模拟流式模型服务并保存 AI 配置
	var mu sync.Mutex
	var seenMessages [][]modelMessage
	blockCh := make(chan struct{})
	var blockOnce sync.Once
	modelSrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		var payload struct {
			Messages []modelMessage `json:"messages"`
		}
		if err := json.NewDecoder(r.Body).Decode(&payload); err != nil {
			t.Error(err)
			return
		}
		mu.Lock()
		seenMessages = append(seenMessages, payload.Messages)
		turn := len(seenMessages)
		mu.Unlock()

		w.Header().Set("Content-Type", "text/event-stream")
		if turn == 3 {
			// 第 3 轮用于测试打断：阻塞直到请求取消
			select {
			case <-r.Context().Done():
			case <-blockCh:
			}
			return
		}
		fmt.Fprintf(w, "data: %s\n\n", `{"choices":[{"delta":{"reasoning_content":"想"}} ]}`)
		fmt.Fprintf(w, "data: %s\n\n", fmt.Sprintf(`{"choices":[{"delta":{"content":"回复%d"},"finish_reason":"stop"}]}`, turn))
		fmt.Fprintf(w, "data: [DONE]\n\n")
		w.(http.Flusher).Flush()
	}))
	defer func() {
		blockOnce.Do(func() { close(blockCh) })
		modelSrv.Close()
	}()

	rec = adminReq(t, h, "PUT", "/admin/api/document-ai", map[string]any{
		"endpoint": modelSrv.URL,
		"model":    "test-chat-model",
		"format":   "chat_completions",
		"key":      "sk-test",
	})
	if rec.Code != 200 {
		t.Fatalf("configure ai status = %d body = %s", rec.Code, rec.Body.String())
	}

	// 4、第 1 轮对话
	rec = adminReq(t, h, "POST", "/admin/p/api/sessions/"+sess.ID+"/messages", map[string]any{"text": "第一问", "clientId": "c1"})
	if rec.Code != 202 {
		t.Fatalf("send 1 status = %d body = %s", rec.Code, rec.Body.String())
	}
	waitIdle := func() {
		t.Helper()
		deadline := time.Now().Add(3 * time.Second)
		for time.Now().Before(deadline) {
			cur, err := s.Store.Session(t.Context(), sess.ID)
			if err == nil && cur.State == "idle" && strings.Contains(cur.Preview, "回复") {
				return
			}
			time.Sleep(20 * time.Millisecond)
		}
	}
	waitIdle()

	// 5、第 2 轮对话应携带第 1 轮上下文
	rec = adminReq(t, h, "POST", "/admin/p/api/sessions/"+sess.ID+"/messages", map[string]any{"text": "第二问", "clientId": "c2"})
	if rec.Code != 202 {
		t.Fatalf("send 2 status = %d body = %s", rec.Code, rec.Body.String())
	}
	deadline := time.Now().Add(3 * time.Second)
	for time.Now().Before(deadline) {
		cur, err := s.Store.Session(t.Context(), sess.ID)
		if err == nil && cur.State == "idle" && cur.Preview == "回复2" {
			break
		}
		time.Sleep(20 * time.Millisecond)
	}

	mu.Lock()
	if len(seenMessages) != 2 {
		mu.Unlock()
		t.Fatalf("expected 2 model calls, got %d", len(seenMessages))
	}
	second := seenMessages[1]
	mu.Unlock()
	// system + user(第一问) + assistant(回复1) + user(第二问)
	if len(second) != 4 || second[1].Content != "第一问" || second[2].Content != "回复1" || second[3].Content != "第二问" {
		t.Fatalf("unexpected multi-turn context: %+v", second)
	}

	// 6、第 3 轮打断
	rec = adminReq(t, h, "POST", "/admin/p/api/sessions/"+sess.ID+"/messages", map[string]any{"text": "第三问", "clientId": "c3"})
	if rec.Code != 202 {
		t.Fatalf("send 3 status = %d body = %s", rec.Code, rec.Body.String())
	}
	time.Sleep(40 * time.Millisecond)
	rec = adminReq(t, h, "POST", "/admin/p/api/sessions/"+sess.ID+"/interrupt", nil)
	if rec.Code != 200 {
		t.Fatalf("interrupt status = %d body = %s", rec.Code, rec.Body.String())
	}
	deadline = time.Now().Add(3 * time.Second)
	for time.Now().Before(deadline) {
		cur, err := s.Store.Session(t.Context(), sess.ID)
		if err == nil && cur.State == "idle" {
			return
		}
		time.Sleep(20 * time.Millisecond)
	}
	t.Fatal("session did not return to idle after interrupt")
}

func TestAIChatContextWindow(t *testing.T) {
	s := newTestServer(t)
	ctx := context.Background()
	sess, err := s.Store.CreateSession(ctx, store.Session{
		ID: "ai-context", Kind: KindAIChat, Title: aiChatTitle, State: "idle",
	})
	if err != nil {
		t.Fatal(err)
	}
	// 每轮插入 400 条流式增量，5 轮共 2000 多条事件，覆盖需要翻页的情况
	for i := 1; i <= 5; i++ {
		if _, err := s.Store.AppendEvent(ctx, sess.ID, "msg.user", map[string]string{"text": fmt.Sprintf("问题%d", i)}); err != nil {
			t.Fatal(err)
		}
		for j := 0; j < 400; j++ {
			if _, err := s.Store.AppendEvent(ctx, sess.ID, "msg.delta", map[string]string{"text": "增量"}); err != nil {
				t.Fatal(err)
			}
		}
		if _, err := s.Store.AppendEvent(ctx, sess.ID, "msg.done", map[string]string{"text": fmt.Sprintf("回答%d", i)}); err != nil {
			t.Fatal(err)
		}
	}
	// 当前用户消息还没回答，不应被当成历史
	if _, err := s.Store.AppendEvent(ctx, sess.ID, "msg.user", map[string]string{"text": "当前问题"}); err != nil {
		t.Fatal(err)
	}

	history, err := s.aiHistory(ctx, sess.ID)
	if err != nil {
		t.Fatal(err)
	}
	if len(history) != 10 || history[0].Content != "问题1" || history[9].Content != "回答5" {
		t.Fatalf("默认上下文窗口异常: %+v", history)
	}

	// 把窗口缩小到最近 2 轮
	if _, err := s.Cfg.Update(func(c *config.Config) { c.DocumentAI.ContextTurns = 2 }); err != nil {
		t.Fatal(err)
	}
	history, err = s.aiHistory(ctx, sess.ID)
	if err != nil {
		t.Fatal(err)
	}
	if len(history) != 4 || history[0].Content != "问题4" || history[3].Content != "回答5" {
		t.Fatalf("自定义上下文窗口异常: %+v", history)
	}
}

func TestDocumentAIContextTurnsValidation(t *testing.T) {
	s := newTestServer(t)
	h := s.AdminHandler()
	rec := adminReq(t, h, "PUT", "/admin/api/document-ai", map[string]any{
		"endpoint":     "https://api.example.com/v1/messages",
		"model":        "m1",
		"format":       "messages",
		"contextTurns": 7,
	})
	if rec.Code != 200 {
		t.Fatalf("保存上下文轮数失败: %d %s", rec.Code, rec.Body.String())
	}
	if got := s.Cfg.Get().DocumentAI.ContextTurns; got != 7 {
		t.Fatalf("上下文轮数 = %d, want 7", got)
	}
	rec = adminReq(t, h, "PUT", "/admin/api/document-ai", map[string]any{
		"endpoint":     "https://api.example.com/v1/messages",
		"model":        "m1",
		"format":       "messages",
		"contextTurns": 101,
	})
	if rec.Code != 400 || !strings.Contains(rec.Body.String(), "invalid_context_turns") {
		t.Fatalf("超限上下文轮数应返回 400: %d %s", rec.Code, rec.Body.String())
	}
	rec = adminReq(t, h, "GET", "/admin/p/api/document-ai", nil)
	if rec.Code != 200 || !strings.Contains(rec.Body.String(), `"contextTurns":7`) {
		t.Fatalf("读取上下文轮数失败: %d %s", rec.Code, rec.Body.String())
	}
}

func TestAIChatUsesSessionInstruction(t *testing.T) {
	s := newTestServer(t)
	var got []modelMessage
	modelSrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		var payload struct {
			Messages []modelMessage `json:"messages"`
		}
		if err := json.NewDecoder(r.Body).Decode(&payload); err != nil {
			t.Error(err)
			return
		}
		got = payload.Messages
		w.Header().Set("Content-Type", "text/event-stream")
		fmt.Fprintf(w, "data: %s\n\n", `{"choices":[{"delta":{"content":"好"},"finish_reason":"stop"}]}`)
		fmt.Fprint(w, "data: [DONE]\n\n")
		w.(http.Flusher).Flush()
	}))
	defer modelSrv.Close()
	h := s.AdminHandler()
	if rec := adminReq(t, h, "PUT", "/admin/api/document-ai", map[string]any{
		"endpoint": modelSrv.URL, "model": "m", "format": "chat_completions",
	}); rec.Code != 200 {
		t.Fatalf("配置 AI 失败: %d %s", rec.Code, rec.Body.String())
	}
	rec := adminReq(t, h, "POST", "/admin/p/api/sessions", map[string]any{
		"kind": KindAIChat, "instruction": "你是一名翻译助手，只输出译文。",
	})
	if rec.Code != 201 {
		t.Fatalf("创建 AI 会话失败: %d %s", rec.Code, rec.Body.String())
	}
	var sess store.Session
	if err := json.Unmarshal(rec.Body.Bytes(), &sess); err != nil {
		t.Fatal(err)
	}
	rec = adminReq(t, h, "POST", "/admin/p/api/sessions/"+sess.ID+"/messages", map[string]any{"text": "你好"})
	if rec.Code != 202 {
		t.Fatalf("发送消息失败: %d %s", rec.Code, rec.Body.String())
	}
	deadline := time.Now().Add(3 * time.Second)
	for time.Now().Before(deadline) {
		cur, err := s.Store.Session(t.Context(), sess.ID)
		if err == nil && cur.State == "idle" && cur.Preview == "好" {
			break
		}
		time.Sleep(20 * time.Millisecond)
	}
	if len(got) == 0 || got[0].Role != "system" || got[0].Content != "你是一名翻译助手，只输出译文。" {
		t.Fatalf("角色预设提示词未作为系统提示发送: %+v", got)
	}
}

func TestDocumentAIKeepsKeyWhenFormatChanges(t *testing.T) {
	s := newTestServer(t)
	h := s.AdminHandler()
	rec := adminReq(t, h, "PUT", "/admin/api/document-ai", map[string]any{
		"endpoint": "https://api.example.com/v1/messages",
		"model":    "m1",
		"format":   "messages",
		"key":      "sk-keep",
	})
	if rec.Code != 200 {
		t.Fatalf("首次保存失败: %d %s", rec.Code, rec.Body.String())
	}
	rec = adminReq(t, h, "PUT", "/admin/api/document-ai", map[string]any{
		"endpoint": "https://api.example.com/v1/messages",
		"model":    "m1",
		"format":   "chat_completions",
		"key":      "",
	})
	if rec.Code != 200 {
		t.Fatalf("切换格式保存失败: %d %s", rec.Code, rec.Body.String())
	}
	if got := s.Cfg.Get().DocumentAI.Key; got != "sk-keep" {
		t.Fatalf("切换接口格式后密钥被清空: %q", got)
	}
}
