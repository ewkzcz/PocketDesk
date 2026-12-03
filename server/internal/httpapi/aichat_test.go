package httpapi

import (
	"bytes"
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
