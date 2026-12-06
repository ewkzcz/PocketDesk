package httpapi

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/ewkzcz/pocketdesk/server/internal/config"
	"github.com/ewkzcz/pocketdesk/server/internal/session"
	"github.com/ewkzcz/pocketdesk/server/internal/store"
)

func TestDocumentModelStreamsTextAndReasoning(t *testing.T) {
	cases := []struct {
		format string
		events []string
	}{
		{"chat_completions", []string{
			`{"choices":[{"delta":{"reasoning_content":"理由"}}]}`,
			`{"choices":[{"delta":{"content":"答"}}]}`,
			`{"choices":[{"delta":{"content":"案"},"finish_reason":"stop"}]}`,
			`[DONE]`,
		}},
		{"responses", []string{
			`{"type":"response.reasoning_summary_text.delta","delta":"理由"}`,
			`{"type":"response.output_text.delta","delta":"答"}`,
			`{"type":"response.output_text.delta","delta":"案"}`,
			`{"type":"response.completed"}`,
		}},
		{"messages", []string{
			`{"type":"content_block_delta","delta":{"type":"thinking_delta","thinking":"理由"}}`,
			`{"type":"content_block_delta","delta":{"type":"signature_delta","signature":"opaque"}}`,
			`{"type":"content_block_delta","delta":{"type":"text_delta","text":"答"}}`,
			`{"type":"content_block_delta","delta":{"type":"text_delta","text":"案"}}`,
			`{"type":"message_stop"}`,
		}},
	}
	for _, tc := range cases {
		t.Run(tc.format, func(t *testing.T) {
			provider := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				var payload map[string]any
				if err := json.NewDecoder(r.Body).Decode(&payload); err != nil || payload["stream"] != true {
					t.Error("stream not requested", err)
				}
				w.Header().Set("Content-Type", "text/event-stream")
				for _, event := range tc.events {
					fmt.Fprintf(w, "data: %s\r\n\r\n", event)
					w.(http.Flusher).Flush()
				}
			}))
			defer provider.Close()
			endpoint, _ := url.Parse(provider.URL)
			var events []string
			cfg := config.DocumentAI{Model: "test", Format: tc.format}
			result, err := askDocumentModel(context.Background(), endpoint, cfg, "note.md", "source", nil, "question", func(kind string, value any) error {
				events = append(events, fmt.Sprint(kind, ":", value))
				return nil
			})
			if err != nil || result.Answer != "答案" || result.Reasoning != "理由" {
				t.Fatalf("result = %+v, error = %v", result, err)
			}
			if got := fmt.Sprint(events); got != "[reasoning:理由 answer:答 answer:案]" {
				t.Fatalf("unexpected events %s", got)
			}
		})
	}
}

func TestDocumentAskBackgroundAndResume(t *testing.T) {
	s := newTestServer(t)
	wsDir := t.TempDir()
	docPath := filepath.Join(wsDir, "note.md")
	if err := os.WriteFile(docPath, []byte("# Title\nBody text\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	ctx := context.Background()
	ws := store.Workspace{ID: "w1", Name: "w1", RootPath: wsDir}
	if err := s.Store.SaveWorkspace(ctx, ws); err != nil {
		t.Fatal(err)
	}
	chat, err := s.Store.CreateDocumentChat(ctx, ws.ID, "note.md", store.DocumentChat{ID: "c1", MaxTurns: 10})
	if err != nil {
		t.Fatal(err)
	}
	release := make(chan struct{})
	provider := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/event-stream")
		fmt.Fprintf(w, "data: {\"choices\":[{\"delta\":{\"content\":\"第一部分\"}}]}\r\n\r\n")
		w.(http.Flusher).Flush()
		<-release
		fmt.Fprintf(w, "data: {\"choices\":[{\"delta\":{\"content\":\"第二部分\"},\"finish_reason\":\"stop\"}]}\r\n\r\n")
		fmt.Fprintf(w, "data: [DONE]\r\n\r\n")
		w.(http.Flusher).Flush()
	}))
	defer provider.Close()
	_, err = s.Cfg.Update(func(c *config.Config) {
		c.DocumentAI = config.DocumentAI{Endpoint: provider.URL, Model: "test", Format: config.DocumentCompletions}
	})
	if err != nil {
		t.Fatal(err)
	}

	h := s.AdminHandler()
	reqCtx, cancelReq := context.WithCancel(ctx)
	req1 := httptest.NewRequest(http.MethodPost, "http://127.0.0.1/admin/p/api/ws/w1/document-chats/"+chat.ID+"/turns?path=note.md", strings.NewReader(`{"question":"总结一下"}`)).WithContext(reqCtx)
	req1.RemoteAddr = "127.0.0.1:12345"
	req1.Header.Set("X-PD-Key", s.AdminKey)
	req1.Header.Set("Content-Type", "application/json")
	req1.Header.Set("Accept", "text/event-stream")
	done1 := make(chan *httptest.ResponseRecorder, 1)
	go func() {
		rec := httptest.NewRecorder()
		h.ServeHTTP(rec, req1)
		done1 <- rec
	}()

	// 等待服务端已经发出第一段并将进行中的回答记录到 activeTurn
	deadline := time.Now().Add(3 * time.Second)
	for time.Now().Before(deadline) {
		rec := adminReq(t, h, http.MethodGet, "/admin/p/api/ws/w1/document-chats/"+chat.ID+"?path=note.md", nil)
		if rec.Code == 200 && strings.Contains(rec.Body.String(), `"activeTurn"`) && strings.Contains(rec.Body.String(), "第一部分") {
			break
		}
		time.Sleep(20 * time.Millisecond)
	}
	// 模拟前端切换页面取消首次请求，服务端应继续持有并完成后续输出
	cancelReq()
	<-done1

	recResume := httptest.NewRequest(http.MethodPost, "http://127.0.0.1/admin/p/api/ws/w1/document-chats/"+chat.ID+"/turns?path=note.md", strings.NewReader(`{"resume":true}`))
	recResume.RemoteAddr = "127.0.0.1:12345"
	recResume.Header.Set("X-PD-Key", s.AdminKey)
	recResume.Header.Set("Content-Type", "application/json")
	recResume.Header.Set("Accept", "text/event-stream")
	wResume := httptest.NewRecorder()
	done2 := make(chan struct{})
	go func() {
		h.ServeHTTP(wResume, recResume)
		close(done2)
	}()
	time.Sleep(40 * time.Millisecond)
	close(release)
	<-done2

	body := wResume.Body.String()
	if !strings.Contains(body, "event: start") || !strings.Contains(body, "第一部分") || !strings.Contains(body, "第二部分") || !strings.Contains(body, "event: done") {
		t.Fatalf("resume SSE missing expected events: %s", body)
	}
	saved, err := s.Store.DocumentChat(ctx, ws.ID, "note.md", chat.ID)
	if err != nil || len(saved.Turns) != 1 || saved.Turns[0].Answer != "第一部分第二部分" {
		t.Fatalf("saved turns = %+v, err = %v", saved.Turns, err)
	}
}

func TestConfigureDocumentAIAllowsPrivateLANHTTP(t *testing.T) {
	s := newTestServer(t)
	h := s.AdminHandler()
	rec := adminReq(t, h, http.MethodPut, "/admin/p/api/document-ai", map[string]any{
		"endpoint": "http://192.168.1.50:11434/v1/chat/completions",
		"model":    "qwen2.5:14b",
		"format":   "chat_completions",
		"key":      "local-key",
	})
	if rec.Code != http.StatusOK {
		t.Fatalf("HTTP 局域网模型保存失败: code=%d body=%s", rec.Code, rec.Body.String())
	}
	got := adminReq(t, h, http.MethodGet, "/admin/p/api/document-ai", nil)
	if got.Code != http.StatusOK || !strings.Contains(got.Body.String(), "http://192.168.1.50:11434/v1/chat/completions") {
		t.Fatalf("读取保存的局域网 HTTP 模型失败: code=%d body=%s", got.Code, got.Body.String())
	}
}

func TestQueueEndpoints(t *testing.T) {
	s := newTestServer(t)
	s.Sessions = session.New(session.Deps{Store: s.Store, Hub: s.Hub})
	h := s.AdminHandler()
	if rec := adminReq(t, h, http.MethodPatch, "/admin/p/api/sessions/s1/queue/c1", map[string]any{"text": ""}); rec.Code != http.StatusBadRequest {
		t.Fatalf("空内容编辑排队应返回 400: code=%d body=%s", rec.Code, rec.Body.String())
	}
	if rec := adminReq(t, h, http.MethodPatch, "/admin/p/api/sessions/s1/queue/c1", map[string]any{"text": "updated"}); rec.Code != http.StatusNotFound {
		t.Fatalf("不存在的排队消息编辑应返回 404: code=%d body=%s", rec.Code, rec.Body.String())
	}
	if rec := adminReq(t, h, http.MethodDelete, "/admin/p/api/sessions/s1/queue/c1", nil); rec.Code != http.StatusNotFound {
		t.Fatalf("不存在的排队消息撤销应返回 404: code=%d body=%s", rec.Code, rec.Body.String())
	}
	if rec := adminReq(t, h, http.MethodPost, "/admin/p/api/sessions/s1/queue/c1/force", nil); rec.Code != http.StatusNotFound {
		t.Fatalf("不存在的排队消息强制提交应返回 404: code=%d body=%s", rec.Code, rec.Body.String())
	}
}

func TestAskDocumentModelContextTurns(t *testing.T) {
	var got []modelMessage
	provider := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		var payload struct {
			Messages []modelMessage `json:"messages"`
		}
		if err := json.NewDecoder(r.Body).Decode(&payload); err != nil {
			t.Error(err)
			return
		}
		got = payload.Messages
		w.Header().Set("Content-Type", "application/json")
		_, _ = io.WriteString(w, `{"choices":[{"message":{"content":"ok"}}]}`)
	}))
	defer provider.Close()
	endpoint, _ := url.Parse(provider.URL)
	turns := []store.DocumentTurn{
		{Question: "q1", Answer: "a1"},
		{Question: "q2", Answer: "a2"},
		{Question: "q3", Answer: "a3"},
	}
	cfg := config.DocumentAI{Model: "m", Format: config.DocumentCompletions, ContextTurns: 2}
	if _, err := askDocumentModel(context.Background(), endpoint, cfg, "note.md", "source", turns, "now", nil); err != nil {
		t.Fatal(err)
	}
	// system + 文档 + 最近 2 轮问答 + 当前问题
	if len(got) != 7 ||
		got[1].Content != "Document: note.md\n\nsource" ||
		got[2].Content != "q2" || got[3].Content != "a2" ||
		got[4].Content != "q3" || got[5].Content != "a3" ||
		got[6].Content != "now" {
		t.Fatalf("上下文轮数未生效: %+v", got)
	}
}
