package httpapi

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"mime/multipart"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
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

func TestDocumentModelAcceptsSSEWithoutDoneOrContentType(t *testing.T) {
	provider := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		fmt.Fprint(w, "event: content_block_delta\n")
		fmt.Fprint(w, "data: {\"delta\":{\"type\":\"text_delta\",\"text\":\"可用\"}}\n\n")
		fmt.Fprint(w, "event: content_block_delta\n")
		fmt.Fprint(w, "data: {\"delta\":{\"type\":\"text_delta\",\"text\":\"回答\"}}\n\n")
	}))
	defer provider.Close()
	endpoint, _ := url.Parse(provider.URL)
	cfg := config.DocumentAI{Model: "test", Format: config.DocumentMessages}
	result, err := askDocumentModel(context.Background(), endpoint, cfg, "note.md", "source", nil, "question", nil)
	if err != nil || result.Answer != "可用回答" {
		t.Fatalf("result = %+v, error = %v", result, err)
	}
}

func TestDocumentModelRetriesEmptyReply(t *testing.T) {
	calls := 0
	provider := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		calls++
		w.Header().Set("Content-Type", "application/json")
		if calls == 1 {
			_, _ = io.WriteString(w, `{"choices":[]}`)
			return
		}
		_, _ = io.WriteString(w, `{"choices":[{"message":{"content":"重试成功"}}]}`)
	}))
	defer provider.Close()
	endpoint, _ := url.Parse(provider.URL)
	result, err := askDocumentModel(context.Background(), endpoint, config.DocumentAI{Model: "test", Format: config.DocumentCompletions}, "note.md", "source", nil, "question", nil)
	if err != nil || result.Answer != "重试成功" || calls != 2 {
		t.Fatalf("result=%+v calls=%d err=%v", result, calls, err)
	}
}

func TestDocumentModelKeepsFinalSSELineWithoutBlankLine(t *testing.T) {
	provider := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		_, _ = io.WriteString(w, `data: {"choices":[{"delta":{"content":"最后一段"}}]}`)
	}))
	defer provider.Close()
	endpoint, _ := url.Parse(provider.URL)
	result, err := askDocumentModel(context.Background(), endpoint, config.DocumentAI{Model: "test", Format: config.DocumentCompletions}, "note.md", "source", nil, "question", nil)
	if err != nil || result.Answer != "最后一段" {
		t.Fatalf("result=%+v err=%v", result, err)
	}
}

func TestDocumentModelAcceptsContentParts(t *testing.T) {
	provider := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/event-stream")
		fmt.Fprint(w, "data: {\"choices\":[{\"delta\":{\"content\":[{\"type\":\"text\",\"text\":\"分段\"}]}}]}\n\n")
		fmt.Fprint(w, "data: {\"choices\":[{\"delta\":{\"content\":[{\"type\":\"text\",\"text\":\"回答\"}]}}]}\n\n")
	}))
	defer provider.Close()
	endpoint, _ := url.Parse(provider.URL)
	cfg := config.DocumentAI{Model: "test", Format: config.DocumentCompletions}
	result, err := askDocumentModel(context.Background(), endpoint, cfg, "note.md", "source", nil, "question", nil)
	if err != nil || result.Answer != "分段回答" {
		t.Fatalf("result = %+v, error = %v", result, err)
	}
}

func TestDocumentAttachmentSourceExtractsText(t *testing.T) {
	s := newTestServer(t)
	if err := s.Store.SaveWorkspace(context.Background(), store.Workspace{ID: "w1", Name: "w1", RootPath: t.TempDir()}); err != nil {
		t.Fatal(err)
	}
	var body bytes.Buffer
	mw := multipart.NewWriter(&body)
	part, _ := mw.CreateFormFile("file", "附加.txt")
	_, _ = part.Write([]byte("附件中的文字"))
	_ = mw.Close()
	req := httptest.NewRequest(http.MethodPost, "http://127.0.0.1/admin/p/api/ws/w1/document-extract", &body)
	req.RemoteAddr = "127.0.0.1:12345"
	req.Header.Set("X-PD-Key", s.AdminKey)
	req.Header.Set("Content-Type", mw.FormDataContentType())
	rec := httptest.NewRecorder()
	s.AdminHandler().ServeHTTP(rec, req)
	if rec.Code != http.StatusOK || !strings.Contains(rec.Body.String(), "附件中的文字") {
		t.Fatalf("extract status=%d body=%s", rec.Code, rec.Body.String())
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

func TestDocumentAskInterruptSavesPartialAndUnlocks(t *testing.T) {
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
	hold := make(chan struct{})
	defer close(hold)
	reqCount := 0
	provider := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		reqCount++
		w.Header().Set("Content-Type", "text/event-stream")
		if reqCount == 1 {
			fmt.Fprintf(w, "data: {\"choices\":[{\"delta\":{\"content\":\"先生成一半\"}}]}\r\n\r\n")
			w.(http.Flusher).Flush()
			select {
			case <-r.Context().Done():
			case <-hold:
			}
			return
		}
		fmt.Fprintf(w, "data: {\"choices\":[{\"delta\":{\"content\":\"下一轮回答\"},\"finish_reason\":\"stop\"}]}\r\n\r\n")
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
	req1 := httptest.NewRequest(http.MethodPost, "http://127.0.0.1/admin/p/api/ws/w1/document-chats/"+chat.ID+"/turns?path=note.md", strings.NewReader(`{"question":"第一个问题"}`))
	req1.RemoteAddr = "127.0.0.1:12345"
	req1.Header.Set("X-PD-Key", s.AdminKey)
	req1.Header.Set("Content-Type", "application/json")
	req1.Header.Set("Accept", "text/event-stream")
	rec1 := httptest.NewRecorder()
	done1 := make(chan struct{})
	go func() {
		h.ServeHTTP(rec1, req1)
		close(done1)
	}()

	deadline := time.Now().Add(3 * time.Second)
	for time.Now().Before(deadline) {
		rec := adminReq(t, h, http.MethodGet, "/admin/p/api/ws/w1/document-chats/"+chat.ID+"?path=note.md", nil)
		if rec.Code == 200 && strings.Contains(rec.Body.String(), "先生成一半") {
			break
		}
		time.Sleep(20 * time.Millisecond)
	}

	intRec := adminReq(t, h, http.MethodPost, "/admin/p/api/ws/w1/document-chats/"+chat.ID+"/interrupt?path=note.md", nil)
	if intRec.Code != http.StatusOK || !strings.Contains(intRec.Body.String(), `"interrupted":true`) {
		t.Fatalf("interrupt failed: code=%d body=%s", intRec.Code, intRec.Body.String())
	}
	<-done1

	sseBody := rec1.Body.String()
	if !strings.Contains(sseBody, "event: interrupted") || !strings.Contains(sseBody, "先生成一半") {
		t.Fatalf("expected interrupted SSE with partial answer, got: %s", sseBody)
	}

	got := adminReq(t, h, http.MethodGet, "/admin/p/api/ws/w1/document-chats/"+chat.ID+"?path=note.md", nil)
	if got.Code != http.StatusOK || strings.Contains(got.Body.String(), `"activeTurn"`) {
		t.Fatalf("expected clean chat state after interrupt, got: code=%d body=%s", got.Code, got.Body.String())
	}

	rec2 := adminReq(t, h, http.MethodPost, "/admin/p/api/ws/w1/document-chats/"+chat.ID+"/turns?path=note.md", map[string]any{"question": "紧接着问第二个"})
	if rec2.Code != http.StatusOK || !strings.Contains(rec2.Body.String(), "下一轮回答") {
		t.Fatalf("expected second question to run immediately after interrupt, got: code=%d body=%s", rec2.Code, rec2.Body.String())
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

func TestDocumentAISystemPromptAndPresets(t *testing.T) {
	s := newTestServer(t)
	wsDir := t.TempDir()
	if err := os.WriteFile(filepath.Join(wsDir, "doc.md"), []byte("# Study\ncontent\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	ctx := context.Background()
	ws := store.Workspace{ID: "w1", Name: "w1", RootPath: wsDir}
	if err := s.Store.SaveWorkspace(ctx, ws); err != nil {
		t.Fatal(err)
	}

	var seenSystem []string
	provider := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		var payload struct {
			Messages []modelMessage `json:"messages"`
		}
		if err := json.NewDecoder(r.Body).Decode(&payload); err != nil {
			t.Error(err)
			return
		}
		seenSystem = append(seenSystem, payload.Messages[0].Content)
		w.Header().Set("Content-Type", "application/json")
		_, _ = io.WriteString(w, `{"choices":[{"message":{"content":"ok"}}]}`)
	}))
	defer provider.Close()

	h := s.AdminHandler()
	rec := adminReq(t, h, http.MethodPut, "/admin/p/api/document-ai", map[string]any{
		"endpoint":     provider.URL,
		"model":        "m",
		"format":       "chat_completions",
		"systemPrompt": "默认扩展学习提示词",
		"promptPresets": []map[string]any{
			{"id": "p1", "name": "费曼学习", "prompt": "用费曼学习法讲解"},
		},
	})
	if rec.Code != http.StatusOK {
		t.Fatalf("save document-ai failed: code=%d body=%s", rec.Code, rec.Body.String())
	}
	gotCfg := adminReq(t, h, http.MethodGet, "/admin/p/api/document-ai", nil)
	if !strings.Contains(gotCfg.Body.String(), "默认扩展学习提示词") || !strings.Contains(gotCfg.Body.String(), "费曼学习") {
		t.Fatalf("unexpected document-ai body: %s", gotCfg.Body.String())
	}

	// 1、新建带独立系统提示词的文档对话
	createRec := adminReq(t, h, http.MethodPost, "/admin/p/api/ws/w1/document-chats?path=doc.md", map[string]any{
		"maxTurns":     10,
		"systemPrompt": "用费曼学习法讲解",
	})
	if createRec.Code != http.StatusCreated {
		t.Fatalf("create chat failed: code=%d body=%s", createRec.Code, createRec.Body.String())
	}
	var created store.DocumentChat
	if err := json.Unmarshal(createRec.Body.Bytes(), &created); err != nil {
		t.Fatal(err)
	}
	if created.SystemPrompt != "用费曼学习法讲解" {
		t.Fatalf("chat systemPrompt = %q", created.SystemPrompt)
	}

	// 2、发问时优先使用对话级系统提示词
	askRec := adminReq(t, h, http.MethodPost, "/admin/p/api/ws/w1/document-chats/"+created.ID+"/turns?path=doc.md", map[string]any{
		"question": "解释一下",
	})
	if askRec.Code != http.StatusOK {
		t.Fatalf("ask failed: code=%d body=%s", askRec.Code, askRec.Body.String())
	}
	if len(seenSystem) != 1 || seenSystem[0] != "用费曼学习法讲解" {
		t.Fatalf("seenSystem = %v", seenSystem)
	}

	// 3、清空对话级提示词后回退到全局默认系统提示词
	patchRec := adminReq(t, h, http.MethodPatch, "/admin/p/api/ws/w1/document-chats/"+created.ID+"?path=doc.md", map[string]any{
		"title":        "Study",
		"maxTurns":     10,
		"systemPrompt": "",
	})
	if patchRec.Code != http.StatusOK {
		t.Fatalf("patch chat failed: code=%d body=%s", patchRec.Code, patchRec.Body.String())
	}
	askRec2 := adminReq(t, h, http.MethodPost, "/admin/p/api/ws/w1/document-chats/"+created.ID+"/turns?path=doc.md", map[string]any{
		"question": "扩展一下",
	})
	if askRec2.Code != http.StatusOK {
		t.Fatalf("ask2 failed: code=%d body=%s", askRec2.Code, askRec2.Body.String())
	}
	if len(seenSystem) != 2 || seenSystem[1] != "默认扩展学习提示词" {
		t.Fatalf("seenSystem after clear = %v", seenSystem)
	}

	// 4、内置默认提示词支持学习与知识扩展，不强行拒绝文档外问题
	if got := resolveDocumentInstructions("", ""); !strings.Contains(got, "extend knowledge") {
		t.Fatalf("default instructions should encourage knowledge extension: %q", got)
	}
}

func knowledgeTestFixture(t *testing.T, readOnly bool) (*Server, store.Workspace, store.DocumentChat) {
	t.Helper()
	s := newTestServer(t)
	root := t.TempDir()
	if err := os.MkdirAll(filepath.Join(root, "notes"), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(root, "notes", "guide.md"), []byte("# Guide\n\n文档正文\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	ws := store.Workspace{ID: "w1", Name: "w1", RootPath: root, ReadOnly: readOnly}
	if err := s.Store.SaveWorkspace(context.Background(), ws); err != nil {
		t.Fatal(err)
	}
	chat, err := s.Store.CreateDocumentChat(context.Background(), ws.ID, "notes/guide.md", store.DocumentChat{
		ID: "chat-knowledge", MaxTurns: 10,
	})
	if err != nil {
		t.Fatal(err)
	}
	chat, err = s.Store.DocumentChat(context.Background(), ws.ID, "notes/guide.md", chat.ID)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := s.Store.AppendDocumentTurn(context.Background(), ws.ID, "notes/guide.md", chat, store.DocumentTurn{
		Question: "这份文档讲什么？",
		Answer:   "讲的是文档正文和知识整理。",
	}); err != nil {
		t.Fatal(err)
	}
	chat, err = s.Store.DocumentChat(context.Background(), ws.ID, "notes/guide.md", chat.ID)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := s.Store.AppendDocumentTurn(context.Background(), ws.ID, "notes/guide.md", chat, store.DocumentTurn{
		Question: "未选中的内容",
		Answer:   "这段对话不应该进入知识库来源。",
	}); err != nil {
		t.Fatal(err)
	}
	chat, err = s.Store.DocumentChat(context.Background(), ws.ID, "notes/guide.md", chat.ID)
	if err != nil {
		t.Fatal(err)
	}
	return s, ws, chat
}

func TestDocumentKnowledgeCreatesMarkdown(t *testing.T) {
	s, ws, chat := knowledgeTestFixture(t, false)
	var seen string
	provider := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		var payload struct {
			Messages []modelMessage `json:"messages"`
		}
		if err := json.NewDecoder(r.Body).Decode(&payload); err != nil {
			t.Error(err)
		}
		seen = fmt.Sprint(payload.Messages)
		w.Header().Set("Content-Type", "application/json")
		_, _ = io.WriteString(w, `{"choices":[{"message":{"content":"# 学习笔记\n\n- 文档正文\n- 关键结论"}}]}`)
	}))
	defer provider.Close()
	if _, err := s.Cfg.Update(func(c *config.Config) {
		c.DocumentAI = config.DocumentAI{Endpoint: provider.URL, Model: "test", Format: config.DocumentCompletions}
	}); err != nil {
		t.Fatal(err)
	}

	rec := adminReq(t, s.AdminHandler(), http.MethodPost,
		"/admin/p/api/ws/w1/document-chats/"+chat.ID+"/knowledge?path=notes/guide.md",
		map[string]any{"prompt": "按主题整理", "sourceText": "选中的关键结论"})
	if rec.Code != http.StatusCreated {
		t.Fatalf("knowledge status=%d body=%s", rec.Code, rec.Body.String())
	}
	var out map[string]string
	if err := json.Unmarshal(rec.Body.Bytes(), &out); err != nil {
		t.Fatal(err)
	}
	if out["path"] != "notes/知识库/学习笔记.md" || out["name"] != "学习笔记.md" {
		t.Fatalf("unexpected output: %+v", out)
	}
	if !strings.Contains(seen, "选中的关键结论") || strings.Contains(seen, "未选中的内容") {
		t.Fatalf("knowledge model saw invalid source: %s", seen)
	}
	for _, required := range []string{"CSDN", "菜鸟教程", "脱敏", "Q&A", "只输出最终产物"} {
		if !strings.Contains(seen, required) {
			t.Fatalf("knowledge default prompt missing %q: %s", required, seen)
		}
	}
	data, err := os.ReadFile(filepath.Join(ws.RootPath, "notes", "知识库", "学习笔记.md"))
	if err != nil {
		t.Fatal(err)
	}
	if string(data) != "# 学习笔记\n\n- 文档正文\n- 关键结论" {
		t.Fatalf("unexpected knowledge content: %q", data)
	}
	listed := adminReq(t, s.AdminHandler(), http.MethodGet,
		"/admin/p/api/ws/w1/knowledge?source=notes/guide.md&q=学习笔记", nil)
	if listed.Code != http.StatusOK {
		t.Fatalf("knowledge list status=%d body=%s", listed.Code, listed.Body.String())
	}
	var docs []store.KnowledgeDoc
	if err := json.Unmarshal(listed.Body.Bytes(), &docs); err != nil {
		t.Fatal(err)
	}
	if len(docs) != 1 || docs[0].SourcePath != "notes/guide.md" || docs[0].Path != "notes/知识库/学习笔记.md" {
		t.Fatalf("unexpected knowledge metadata: %+v", docs)
	}
}

func TestDocumentKnowledgeRequiresSelection(t *testing.T) {
	s := newTestServer(t)
	root := t.TempDir()
	if err := os.WriteFile(filepath.Join(root, "empty.md"), []byte("# Empty\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := s.Store.SaveWorkspace(context.Background(), store.Workspace{ID: "w1", Name: "w1", RootPath: root}); err != nil {
		t.Fatal(err)
	}
	chat, err := s.Store.CreateDocumentChat(context.Background(), "w1", "empty.md", store.DocumentChat{ID: "empty-chat", MaxTurns: 10})
	if err != nil {
		t.Fatal(err)
	}
	rec := adminReq(t, s.AdminHandler(), http.MethodPost,
		"/admin/p/api/ws/w1/document-chats/"+chat.ID+"/knowledge?path=empty.md", map[string]any{})
	if rec.Code != http.StatusBadRequest || !strings.Contains(rec.Body.String(), "knowledge_source_required") {
		t.Fatalf("empty selection status=%d body=%s", rec.Code, rec.Body.String())
	}
}

func TestDocumentKnowledgeHonorsReadOnly(t *testing.T) {
	s, _, chat := knowledgeTestFixture(t, true)
	rec := adminReq(t, s.AdminHandler(), http.MethodPost,
		"/admin/p/api/ws/w1/document-chats/"+chat.ID+"/knowledge?path=notes/guide.md", map[string]any{"sourceText": "选中的内容"})
	if rec.Code != http.StatusForbidden || !strings.Contains(rec.Body.String(), "read_only") {
		t.Fatalf("read-only status=%d body=%s", rec.Code, rec.Body.String())
	}
}

func TestDocumentKnowledgeModelFailure(t *testing.T) {
	s, _, chat := knowledgeTestFixture(t, false)
	provider := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		http.Error(w, "provider failed", http.StatusInternalServerError)
	}))
	defer provider.Close()
	if _, err := s.Cfg.Update(func(c *config.Config) {
		c.DocumentAI = config.DocumentAI{Endpoint: provider.URL, Model: "test", Format: config.DocumentCompletions}
	}); err != nil {
		t.Fatal(err)
	}
	rec := adminReq(t, s.AdminHandler(), http.MethodPost,
		"/admin/p/api/ws/w1/document-chats/"+chat.ID+"/knowledge?path=notes/guide.md", map[string]any{"sourceText": "选中的内容"})
	if rec.Code != http.StatusBadGateway || !strings.Contains(rec.Body.String(), "document_model_error") {
		t.Fatalf("model failure status=%d body=%s", rec.Code, rec.Body.String())
	}
}

func TestDocumentAISiblingToolsAndFallback(t *testing.T) {
	s := newTestServer(t)
	root := t.TempDir()
	if err := os.MkdirAll(filepath.Join(root, "notes"), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(root, "secret.txt"), []byte("TOP_SECRET_OUTSIDE_DIR"), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(root, "notes", "main.md"), []byte("# 主文档\n这里提到了 sibling"), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(root, "notes", "extra.md"), []byte("# 补充文档\n核心数值是 4242"), 0o644); err != nil {
		t.Fatal(err)
	}
	ws := store.Workspace{ID: "w1", Name: "w1", RootPath: root}
	if err := s.Store.SaveWorkspace(context.Background(), ws); err != nil {
		t.Fatal(err)
	}

	step := 0
	var toolOutputs []string
	var emittedTools []string
	provider := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		var body map[string]any
		if err := json.NewDecoder(r.Body).Decode(&body); err != nil {
			t.Fatal(err)
		}
		msgs, _ := body["messages"].([]any)
		for _, m := range msgs {
			mm, _ := m.(map[string]any)
			if mm["role"] == "tool" {
				toolOutputs = append(toolOutputs, fmt.Sprint(mm["content"]))
			}
		}
		step++
		w.Header().Set("Content-Type", "application/json")
		switch step {
		case 1:
			_, _ = io.WriteString(w, `{"choices":[{"message":{"tool_calls":[{"id":"c1","type":"function","function":{"name":"list_sibling_documents","arguments":"{}"}},{"id":"c2","type":"function","function":{"name":"read_sibling_document","arguments":"{\"filename\":\"../secret.txt\"}"}}]}}]}`)
		case 2:
			_, _ = io.WriteString(w, `{"choices":[{"message":{"tool_calls":[{"id":"c3","type":"function","function":{"name":"read_sibling_document","arguments":"{\"filename\":\"extra.md\"}"}}]}}]}`)
		default:
			_, _ = io.WriteString(w, `{"choices":[{"message":{"content":"结合 extra.md，核心数值是 4242。"}}]}`)
		}
	}))
	defer provider.Close()
	ep, _ := url.Parse(provider.URL)
	cfg := config.DocumentAI{Endpoint: provider.URL, Model: "test", Format: config.DocumentCompletions}
	turn, err := askDocumentModelWithTools(
		context.Background(), ep, cfg, ws, "notes/main.md", "# 主文档", nil, "补充数值是多少", "",
		func(ev string, data any) error {
			if ev == "tool" {
				b, _ := json.Marshal(data)
				emittedTools = append(emittedTools, string(b))
			}
			return nil
		},
	)
	if err != nil {
		t.Fatalf("askDocumentModelWithTools error: %v", err)
	}
	if !strings.Contains(turn.Answer, "4242") {
		t.Fatalf("unexpected answer: %q", turn.Answer)
	}
	joinedOut := strings.Join(toolOutputs, "\n")
	if !strings.Contains(joinedOut, "extra.md") || !strings.Contains(joinedOut, "4242") {
		t.Fatalf("expected extra.md tool output, got %s", joinedOut)
	}
	if strings.Contains(joinedOut, "TOP_SECRET_OUTSIDE_DIR") {
		t.Fatalf("directory traversal leaked outside file: %s", joinedOut)
	}
	if len(emittedTools) != 3 {
		t.Fatalf("expected 3 tool SSE events, got %v", emittedTools)
	}

	// 验证当模型接口不支持 tools 字段返回 400 时，自动降级为无 tools 请求
	fallbackCalls := 0
	fallbackProvider := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		var body map[string]any
		_ = json.NewDecoder(r.Body).Decode(&body)
		fallbackCalls++
		if _, hasTools := body["tools"]; hasTools {
			http.Error(w, `{"error":"tools not supported"}`, http.StatusBadRequest)
			return
		}
		w.Header().Set("Content-Type", "application/json")
		_, _ = io.WriteString(w, `{"choices":[{"message":{"content":"无工具回退回答成功"}}]}`)
	}))
	defer fallbackProvider.Close()
	fbEP, _ := url.Parse(fallbackProvider.URL)
	cfg.Endpoint = fallbackProvider.URL
	turn2, err := askDocumentModelWithTools(context.Background(), fbEP, cfg, ws, "notes/main.md", "# 主文档", nil, "你好", "", nil)
	if err != nil {
		t.Fatalf("fallback failed: %v", err)
	}
	if turn2.Answer != "无工具回退回答成功" || fallbackCalls != 2 {
		t.Fatalf("unexpected fallback result: calls=%d answer=%q", fallbackCalls, turn2.Answer)
	}
}

func TestDocumentAutoAnnotationEndpointsAndCache(t *testing.T) {
	s := newTestServer(t)
	root := t.TempDir()
	if err := os.MkdirAll(filepath.Join(root, "notes"), 0o755); err != nil {
		t.Fatal(err)
	}
	docContent := "# 架构说明\n\n第一段介绍了双层缓存与同步机制。\n\n第二段描述了限流与重试策略。\n"
	if err := os.WriteFile(filepath.Join(root, "notes", "arch.md"), []byte(docContent), 0o644); err != nil {
		t.Fatal(err)
	}
	ws := store.Workspace{ID: "w1", Name: "w1", RootPath: root}
	if err := s.Store.SaveWorkspace(context.Background(), ws); err != nil {
		t.Fatal(err)
	}

	llmCalls := 0
	provider := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		llmCalls++
		var body struct {
			Messages []modelMessage `json:"messages"`
		}
		_ = json.NewDecoder(r.Body).Decode(&body)
		last := ""
		if len(body.Messages) > 0 {
			last = body.Messages[len(body.Messages)-1].Content
		}
		w.Header().Set("Content-Type", "application/json")
		var reply string
		switch {
		case strings.Contains(last, "“你可能想问”"):
			reply = `[{"anchor":"第一段介绍了双层缓存与同步机制。","question":"双层缓存如何保持一致？"},{"anchor":"第二段描述了限流与重试策略。","question":"重试上限是多少？"}]`
		case strings.Contains(last, "用户同意继续追问："):
			reply = `这里是通过版本号与幂等校验避免重复重试。`
		case strings.Contains(last, "重点片段"):
			reply = `{"question":"为什么要做单次幂等？","answer":"避免重复请求放大上游压力。","followUps":["如何设计幂等键？","超时后怎么办？"]}`
		default:
			reply = `{"answer":"采用写穿策略与哈希校验。","followUps":["如何失效旧缓存？","并发请求怎么处理？"]}`
		}
		resp, _ := json.Marshal(map[string]any{
			"choices": []any{map[string]any{"message": map[string]any{"content": reply}}},
		})
		_, _ = w.Write(resp)
	}))
	defer provider.Close()

	if _, err := s.Cfg.Update(func(c *config.Config) {
		c.DocumentAI = config.DocumentAI{Endpoint: provider.URL, Model: "test", Format: config.DocumentCompletions}
	}); err != nil {
		t.Fatal(err)
	}

	// 1. 初始查询为空且未扫描
	rec := adminReq(t, s.AdminHandler(), http.MethodGet, "/admin/p/api/ws/w1/document-annotations?path=notes/arch.md", nil)
	if rec.Code != http.StatusOK {
		t.Fatalf("GET annotations status=%d body=%s", rec.Code, rec.Body.String())
	}
	var listRes struct {
		Scanned bool                       `json:"scanned"`
		Items   []store.DocumentAnnotation `json:"items"`
	}
	_ = json.Unmarshal(rec.Body.Bytes(), &listRes)
	if listRes.Scanned || len(listRes.Items) != 0 {
		t.Fatalf("expected empty unscanned result, got %+v", listRes)
	}

	// 2. 首次提取触发模型，第二次命中缓存不再调用模型
	rec = adminReq(t, s.AdminHandler(), http.MethodPost, "/admin/p/api/ws/w1/document-annotations/extract?path=notes/arch.md", map[string]any{})
	if rec.Code != http.StatusOK {
		t.Fatalf("POST extract status=%d body=%s", rec.Code, rec.Body.String())
	}
	var extractRes struct {
		Scanned bool                       `json:"scanned"`
		Cached  bool                       `json:"cached"`
		Items   []store.DocumentAnnotation `json:"items"`
	}
	_ = json.Unmarshal(rec.Body.Bytes(), &extractRes)
	if !extractRes.Scanned || len(extractRes.Items) != 2 || llmCalls != 1 {
		t.Fatalf("unexpected extract result: calls=%d res=%+v", llmCalls, extractRes)
	}
	rec = adminReq(t, s.AdminHandler(), http.MethodPost, "/admin/p/api/ws/w1/document-annotations/extract?path=notes/arch.md", map[string]any{})
	var extractCached struct {
		Cached bool `json:"cached"`
	}
	_ = json.Unmarshal(rec.Body.Bytes(), &extractCached)
	if !extractCached.Cached || llmCalls != 1 {
		t.Fatalf("expected extract cache hit, cached=%v calls=%d", extractCached.Cached, llmCalls)
	}

	// 3. 点击光点生成解答并记录进“自动批注记录”会话，重复点击命中缓存
	itemID := extractRes.Items[0].ID
	rec = adminReq(t, s.AdminHandler(), http.MethodPost, "/admin/p/api/ws/w1/document-annotations/answer?path=notes/arch.md", map[string]any{"id": itemID})
	if rec.Code != http.StatusOK {
		t.Fatalf("POST answer status=%d body=%s", rec.Code, rec.Body.String())
	}
	var answered store.DocumentAnnotation
	_ = json.Unmarshal(rec.Body.Bytes(), &answered)
	if answered.Answer == "" || len(answered.FollowUps) != 2 || answered.ChatID == "" || llmCalls != 2 {
		t.Fatalf("unexpected answered annotation: calls=%d item=%+v", llmCalls, answered)
	}
	rec = adminReq(t, s.AdminHandler(), http.MethodPost, "/admin/p/api/ws/w1/document-annotations/answer?path=notes/arch.md", map[string]any{"id": itemID})
	if rec.Code != http.StatusOK || llmCalls != 2 {
		t.Fatalf("expected answer cache hit, status=%d calls=%d", rec.Code, llmCalls)
	}

	// 4. 用户确认后生成追问，重复触发命中缓存
	rec = adminReq(t, s.AdminHandler(), http.MethodPost, "/admin/p/api/ws/w1/document-annotations/followup?path=notes/arch.md", map[string]any{"id": itemID, "index": 0})
	if rec.Code != http.StatusOK {
		t.Fatalf("POST followup status=%d body=%s", rec.Code, rec.Body.String())
	}
	var afterFU store.DocumentAnnotation
	_ = json.Unmarshal(rec.Body.Bytes(), &afterFU)
	if afterFU.FollowUps[0].Answer == "" || llmCalls != 3 {
		t.Fatalf("unexpected followup result: calls=%d item=%+v", llmCalls, afterFU)
	}
	rec = adminReq(t, s.AdminHandler(), http.MethodPost, "/admin/p/api/ws/w1/document-annotations/followup?path=notes/arch.md", map[string]any{"id": itemID, "index": 0})
	if rec.Code != http.StatusOK || llmCalls != 3 {
		t.Fatalf("expected followup cache hit, status=%d calls=%d", rec.Code, llmCalls)
	}

	// 5. 上下文局部解读（双击/右键/停留触发）与缓存
	ctxPayload := map[string]any{
		"anchorText":    "第二段描述了限流与重试策略。",
		"contextBefore": "第一段介绍了双层缓存与同步机制。",
	}
	rec = adminReq(t, s.AdminHandler(), http.MethodPost, "/admin/p/api/ws/w1/document-annotations/context?path=notes/arch.md", ctxPayload)
	if rec.Code != http.StatusOK {
		t.Fatalf("POST context status=%d body=%s", rec.Code, rec.Body.String())
	}
	var ctxAnno store.DocumentAnnotation
	_ = json.Unmarshal(rec.Body.Bytes(), &ctxAnno)
	if ctxAnno.Question == "" || ctxAnno.Answer == "" || llmCalls != 4 {
		t.Fatalf("unexpected context anno: calls=%d item=%+v", llmCalls, ctxAnno)
	}
	rec = adminReq(t, s.AdminHandler(), http.MethodPost, "/admin/p/api/ws/w1/document-annotations/context?path=notes/arch.md", ctxPayload)
	if rec.Code != http.StatusOK || llmCalls != 4 {
		t.Fatalf("expected context cache hit, status=%d calls=%d", rec.Code, llmCalls)
	}

	// 6. 验证对话会话列表中有“AI 增强阅读记录”且保存了对应问答
	chatRec := adminReq(t, s.AdminHandler(), http.MethodGet, "/admin/p/api/ws/w1/document-chats/"+answered.ChatID+"?path=notes/arch.md", nil)
	if chatRec.Code != http.StatusOK {
		t.Fatalf("GET annotation chat status=%d body=%s", chatRec.Code, chatRec.Body.String())
	}
	var chatOut store.DocumentChat
	_ = json.Unmarshal(chatRec.Body.Bytes(), &chatOut)
	if chatOut.Title != "AI 增强阅读记录" || len(chatOut.Turns) < 3 {
		t.Fatalf("expected AI 增强阅读记录 with >=3 turns, got title=%q turns=%d", chatOut.Title, len(chatOut.Turns))
	}

	// 7. 删除其中一轮问答并校验持久化
	delTurnRec := adminReq(t, s.AdminHandler(), http.MethodDelete, "/admin/p/api/ws/w1/document-chats/"+answered.ChatID+"/turns/0?path=notes/arch.md", nil)
	if delTurnRec.Code != http.StatusOK {
		t.Fatalf("DELETE turn status=%d body=%s", delTurnRec.Code, delTurnRec.Body.String())
	}
	var chatAfterDel store.DocumentChat
	_ = json.Unmarshal(delTurnRec.Body.Bytes(), &chatAfterDel)
	if len(chatAfterDel.Turns) != len(chatOut.Turns)-1 {
		t.Fatalf("expected turn count %d after delete, got %d", len(chatOut.Turns)-1, len(chatAfterDel.Turns))
	}

	// 8. 更新 AI 增强阅读配置并触发 force 重扫描
	cfgRec := adminReq(t, s.AdminHandler(), http.MethodPut, "/admin/p/api/document-ai/annotation", map[string]any{
		"autoOnFirstOpen":    true,
		"explainOnDoubleTap": true,
		"density":            "medium",
		"activeModeId":       "terms",
		"modes": []map[string]any{
			{"id": "terms", "name": "专有名词精解", "prompt": "聚焦专有名词", "builtIn": true},
			{"id": "custom1", "name": "自建模式", "prompt": "自建提示词"},
		},
	})
	if cfgRec.Code != http.StatusOK || !strings.Contains(cfgRec.Body.String(), "自建模式") {
		t.Fatalf("PUT annotation config status=%d body=%s", cfgRec.Code, cfgRec.Body.String())
	}
	forceRec := adminReq(t, s.AdminHandler(), http.MethodPost, "/admin/p/api/ws/w1/document-annotations/extract?path=notes/arch.md", map[string]any{"force": true})
	if forceRec.Code != http.StatusOK || llmCalls != 5 {
		t.Fatalf("expected force extract call, status=%d calls=%d body=%s", forceRec.Code, llmCalls, forceRec.Body.String())
	}

	// 9. 直连模式回写保存接口 /save
	rec = adminReq(t, s.AdminHandler(), http.MethodPost, "/admin/p/api/ws/w1/document-annotations/save?path=notes/arch.md", map[string]any{
		"scanned": true,
		"items":   []map[string]any{{"kind": "line", "anchorText": "手动保存句", "question": "手动问题？", "answer": "手动回答"}},
		"turn":    map[string]any{"question": "【AI增强阅读】手动问题？", "answer": "手动回答"},
	})
	if rec.Code != http.StatusOK || !strings.Contains(rec.Body.String(), "手动问题？") {
		t.Fatalf("POST save status=%d body=%s", rec.Code, rec.Body.String())
	}
}

func TestDeleteSessionEvents(t *testing.T) {
	s := newTestServer(t)
	ctx := context.Background()
	ws := store.Workspace{ID: "w1", Name: "w1", RootPath: t.TempDir()}
	if err := s.Store.SaveWorkspace(ctx, ws); err != nil {
		t.Fatal(err)
	}
	sess, err := s.Store.CreateSession(ctx, store.Session{ID: "sess-del", Kind: KindAIChat, Title: "test", WorkspaceID: ws.ID})
	if err != nil {
		t.Fatal(err)
	}
	e1, _ := s.Store.AppendEvent(ctx, sess.ID, "msg.user", map[string]string{"text": "hi"})
	e2, _ := s.Store.AppendEvent(ctx, sess.ID, "msg.done", map[string]string{"id": "1", "text": "hello"})

	rec := adminReq(t, s.AdminHandler(), http.MethodPost, "/admin/p/api/sessions/"+sess.ID+"/events/delete", map[string]any{
		"seqs": []int64{e1.Seq},
	})
	if rec.Code != http.StatusOK {
		t.Fatalf("delete events status=%d body=%s", rec.Code, rec.Body.String())
	}
	evs, err := s.Store.EventsAfter(ctx, sess.ID, 0, 50)
	if err != nil {
		t.Fatal(err)
	}
	if len(evs) != 1 || evs[0].Seq != e2.Seq {
		t.Fatalf("expected only seq %d left, got %+v", e2.Seq, evs)
	}
}

func TestSplitAnnotationChunksAndParseExtracted(t *testing.T) {
	src := "# 标题\n\n" + strings.Repeat("术语A 是第一个专有名词。\n", 3) + "\n" + strings.Repeat("术语B 是第二个专有名词。\n", 3)
	chunks := splitAnnotationChunks(src, 40)
	if len(chunks) < 2 {
		t.Fatalf("expected multiple chunks, got %d", len(chunks))
	}
	for _, c := range chunks {
		if c == "" {
			t.Fatal("chunk should not be empty")
		}
	}
	items := parseExtractedAnnotations("```json\n[{\"anchor\":\"术语A\",\"question\":\"是什么？为什么？\"}]\n```")
	if len(items) != 1 || items[0].Anchor != "术语A" || !strings.Contains(items[0].Question, "为什么") {
		t.Fatalf("unexpected parsed items: %+v", items)
	}
	fallback := parseExtractedAnnotations(`说明文字 {"anchor":"术语B","question":"怎么用？"} 结束`)
	if len(fallback) != 1 || fallback[0].Anchor != "术语B" {
		t.Fatalf("unexpected fallback items: %+v", fallback)
	}
}

func TestVisibleRangeExtractionAndContextSnippet(t *testing.T) {
	wins := splitVisibleWindows("", []string{
		"Win1 AlphaProtocol", "Win2 BetaQueue", "Win3 GammaBus", "Win4 DeltaRing",
		"Win5 EpsilonCache", "Win6 ZetaLock", "Win7 EtaMux", "Win8 ThetaCodec",
	}, annoVisibleMaxWindows, annoChunkRunes)
	if len(wins) != 5 {
		t.Fatalf("expected 5 merged visible windows, got %d", len(wins))
	}
	joined := strings.Join(wins, "\n")
	for _, kw := range []string{"AlphaProtocol", "DeltaRing", "ThetaCodec"} {
		if !strings.Contains(joined, kw) {
			t.Fatalf("merged windows lost %q", kw)
		}
	}

	s := newTestServer(t)
	ctx := context.Background()
	wsDir := t.TempDir()
	ws := store.Workspace{ID: "w-vis", Name: "w-vis", RootPath: wsDir}
	if err := s.Store.SaveWorkspace(ctx, ws); err != nil {
		t.Fatal(err)
	}
	longBody := strings.Repeat("基础段落背景描述。\n", 1800) + "\n重点术语 AnchorNeedle 描述了无锁队列。\n" + strings.Repeat("后续收尾分析段落。\n", 1200)
	if err := os.WriteFile(filepath.Join(wsDir, "long.md"), []byte(longBody), 0o600); err != nil {
		t.Fatal(err)
	}

	var curConc atomic.Int32
	var maxConc atomic.Int32
	var sawAnswerDocLen atomic.Int32

	provider := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		n := curConc.Add(1)
		for {
			prev := maxConc.Load()
			if n <= prev || maxConc.CompareAndSwap(prev, n) {
				break
			}
		}
		defer curConc.Add(-1)
		time.Sleep(35 * time.Millisecond)

		var body struct {
			Messages []modelMessage `json:"messages"`
		}
		_ = json.NewDecoder(r.Body).Decode(&body)
		var allMsgsBuf strings.Builder
		for _, m := range body.Messages {
			allMsgsBuf.WriteString(m.Content)
			allMsgsBuf.WriteByte('\n')
		}
		allMsgs := allMsgsBuf.String()
		docMsg := ""
		for _, m := range body.Messages {
			if strings.HasPrefix(m.Content, "Document: ") {
				docMsg = m.Content
				break
			}
		}
		last := ""
		if len(body.Messages) > 0 {
			last = body.Messages[len(body.Messages)-1].Content
		}
		var reply string
		switch {
		case strings.Contains(docMsg, "AnchorNeedle") && strings.Contains(last, "直击要点"):
			sawAnswerDocLen.Store(int32(len([]rune(docMsg))))
			reply = `{"answer":"无锁队列避免锁竞争。","followUps":["CAS失败怎么处理？","伪共享如何避免？"]}`
		case strings.Contains(docMsg, "SecondBatchTerm"):
			reply = `[{"anchor":"SecondBatchTerm","question":"SecondBatchTerm有什么用？"}]`
		case strings.Contains(docMsg, "AlphaWindow"):
			reply = `[{"anchor":"AlphaWindow","question":"AlphaWindow是什么？"}]`
		case strings.Contains(docMsg, "BetaWindow"):
			reply = `[{"anchor":"BetaWindow","question":"BetaWindow是什么？"}]`
		case strings.Contains(docMsg, "GammaWindow"):
			reply = `[{"anchor":"GammaWindow","question":"GammaWindow是什么？"}]`
		case strings.Contains(docMsg, "DeltaWindow"):
			reply = `[{"anchor":"DeltaWindow","question":"DeltaWindow是什么？"}]`
		case strings.Contains(docMsg, "EpsilonWindow"):
			reply = `[{"anchor":"EpsilonWindow","question":"EpsilonWindow是什么？"}]`
		default:
			if strings.Contains(allMsgs, "AnchorNeedle") {
				reply = `[{"anchor":"AnchorNeedle","question":"AnchorNeedle起什么作用？"}]`
			} else {
				reply = `[]`
			}
		}
		w.Header().Set("Content-Type", "application/json")
		resp, _ := json.Marshal(map[string]any{
			"choices": []any{map[string]any{"message": map[string]any{"content": reply}}},
		})
		_, _ = w.Write(resp)
	}))
	defer provider.Close()

	if _, err := s.Cfg.Update(func(c *config.Config) {
		c.DocumentAI = config.DocumentAI{Endpoint: provider.URL, Model: "test", Format: config.DocumentCompletions}
	}); err != nil {
		t.Fatal(err)
	}

	// 1. 传入 7 个窗口 -> 归并到 5 个并发请求，并发度 <= 5 且 >= 2，不标记全文 scanned
	rec := adminReq(t, s.AdminHandler(), http.MethodPost, "/admin/p/api/ws/w-vis/document-annotations/extract?path=long.md", map[string]any{
		"mode": "visible",
		"windows": []string{
			"段落1 AlphaWindow 核心概念",
			"段落2 BetaWindow 核心概念",
			"段落3 GammaWindow 核心概念",
			"段落4 DeltaWindow 核心概念",
			"段落5 EpsilonWindow 核心概念",
			"段落6 ZetaWindow 核心概念",
			"段落7 AnchorNeedle 扩展说明",
		},
	})
	if rec.Code != http.StatusOK {
		t.Fatalf("POST visible extract status=%d body=%s", rec.Code, rec.Body.String())
	}
	var visRes struct {
		Scanned      bool                       `json:"scanned"`
		Mode         string                     `json:"mode"`
		WindowsCount int                        `json:"windowsCount"`
		Items        []store.DocumentAnnotation `json:"items"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &visRes); err != nil {
		t.Fatal(err)
	}
	if visRes.Mode != "visible" || visRes.WindowsCount != 5 || visRes.Scanned {
		t.Fatalf("unexpected visible extract meta: %+v", visRes)
	}
	if mc := maxConc.Load(); mc < 2 || mc > annoExtractConcurrency {
		t.Fatalf("expected concurrency in [2,%d], got %d", annoExtractConcurrency, mc)
	}
	if len(visRes.Items) == 0 {
		t.Fatal("expected visible items to be extracted")
	}

	// 2. 再滑到另一可见区提取：旧批注不被抹除且仍然保留
	rec2 := adminReq(t, s.AdminHandler(), http.MethodPost, "/admin/p/api/ws/w-vis/document-annotations/extract?path=long.md", map[string]any{
		"mode":        "visible",
		"visibleText": "新页面出现 SecondBatchTerm 负责批处理聚合。",
	})
	if rec2.Code != http.StatusOK {
		t.Fatalf("second visible extract status=%d body=%s", rec2.Code, rec2.Body.String())
	}
	var visRes2 struct {
		Scanned bool                       `json:"scanned"`
		Items   []store.DocumentAnnotation `json:"items"`
	}
	_ = json.Unmarshal(rec2.Body.Bytes(), &visRes2)
	if visRes2.Scanned || !strings.Contains(rec2.Body.String(), "SecondBatchTerm") || len(visRes2.Items) <= len(visRes.Items) {
		t.Fatalf("expected incremental merge without setting scanned, before=%d after=%d body=%s", len(visRes.Items), len(visRes2.Items), rec2.Body.String())
	}

	// 3. 长文档点击单条批注解答时，送给模型的文档上下文应按 snippet 裁剪（远小于整份文档长度）
	var targetID string
	for _, it := range visRes2.Items {
		if it.AnchorText == "AnchorNeedle" {
			targetID = it.ID
			break
		}
	}
	if targetID == "" {
		targetID = visRes2.Items[0].ID
	}
	ansRec := adminReq(t, s.AdminHandler(), http.MethodPost, "/admin/p/api/ws/w-vis/document-annotations/answer?path=long.md", map[string]any{"id": targetID})
	if ansRec.Code != http.StatusOK {
		t.Fatalf("POST answer status=%d body=%s", ansRec.Code, ansRec.Body.String())
	}
	if got := sawAnswerDocLen.Load(); got <= 0 || got > annoSnippetMaxRunes+200 {
		t.Fatalf("expected non-empty clipped snippet <= %d runes, got %d", annoSnippetMaxRunes, got)
	}

	// 4. 重复窗口中出现同锚点不同问法时，服务端按规范化锚点去重，不重复生成词条
	beforeCount := len(visRes2.Items)
	dupRec := adminReq(t, s.AdminHandler(), http.MethodPost, "/admin/p/api/ws/w-vis/document-annotations/extract?path=long.md", map[string]any{
		"mode":        "visible",
		"visibleText": "另一页再次出现 SecondBatchTerm 且需要去重校验。",
	})
	if dupRec.Code != http.StatusOK {
		t.Fatalf("dup visible extract status=%d body=%s", dupRec.Code, dupRec.Body.String())
	}
	var dupRes struct {
		Items []store.DocumentAnnotation `json:"items"`
	}
	_ = json.Unmarshal(dupRec.Body.Bytes(), &dupRes)
	if len(dupRes.Items) != beforeCount {
		t.Fatalf("expected same anchor count %d without duplicates, got %d", beforeCount, len(dupRes.Items))
	}
}

func buildMinimalTestPDF(pageW, pageH float64, contentStream string) []byte {
	var buf strings.Builder
	offsets := make([]int, 6)
	buf.WriteString("%PDF-1.4\n")
	writeObj := func(id int, body string) {
		offsets[id] = buf.Len()
		buf.WriteString(fmt.Sprintf("%d 0 obj\n%s\nendobj\n", id, body))
	}
	writeObj(1, "<< /Type /Catalog /Pages 2 0 R >>")
	writeObj(2, "<< /Type /Pages /Kids [3 0 R] /Count 1 >>")
	writeObj(3, fmt.Sprintf("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 %.0f %.0f] /Resources << /Font << /F1 4 0 R >> >> /Contents 5 0 R >>", pageW, pageH))
	writeObj(4, "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>")
	writeObj(5, fmt.Sprintf("<< /Length %d >>\nstream\n%s\nendstream", len(contentStream), contentStream))

	xrefPos := buf.Len()
	buf.WriteString("xref\n0 6\n0000000000 65535 f \n")
	for id := 1; id <= 5; id++ {
		buf.WriteString(fmt.Sprintf("%010d 00000 n \n", offsets[id]))
	}
	buf.WriteString(fmt.Sprintf("trailer\n<< /Size 6 /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF\n", xrefPos))
	return []byte(buf.String())
}

func TestPDFAnnotationCoordinates(t *testing.T) {
	wsDir := t.TempDir()
	pdfBytes := buildMinimalTestPDF(600, 800, "BT /F1 14 Tf 1 0 0 1 72 700 Tm (TopTerm overview) Tj ET\nBT /F1 14 Tf 1 0 0 1 320 180 Tm (BottomTerm detail) Tj ET")
	if err := os.WriteFile(filepath.Join(wsDir, "sample.pdf"), pdfBytes, 0o644); err != nil {
		t.Fatal(err)
	}
	s := newTestServer(t)
	if err := s.Store.SaveWorkspace(context.Background(), store.Workspace{ID: "w-pdf", Name: "PDF", RootPath: wsDir}); err != nil {
		t.Fatal(err)
	}

	saveRec := adminReq(t, s.AdminHandler(), http.MethodPost, "/admin/p/api/ws/w-pdf/document-annotations/save?path=sample.pdf", map[string]any{
		"scanned": false,
		"items": []map[string]any{
			{"kind": "visible", "anchorText": "TopTerm", "question": "Top?"},
			{"kind": "visible", "anchorText": "Top", "question": "Overlap?"},
			{"kind": "visible", "anchorText": "BottomTerm", "question": "Bottom?"},
		},
	})
	if saveRec.Code != http.StatusOK {
		t.Fatalf("save status=%d body=%s", saveRec.Code, saveRec.Body.String())
	}
	var out struct {
		Items []store.DocumentAnnotation `json:"items"`
	}
	if err := json.Unmarshal(saveRec.Body.Bytes(), &out); err != nil {
		t.Fatal(err)
	}
	if len(out.Items) != 3 {
		t.Fatalf("expected 3 items, got %d", len(out.Items))
	}
	var topPos, botPos store.AnnotationPosition
	for _, it := range out.Items {
		if it.AnchorText == "Top" {
			if len(it.Positions) != 0 {
				t.Fatalf("expected overlapping substring anchor Top to skip already claimed TopTerm glyph range, got %+v", it.Positions)
			}
			continue
		}
		if len(it.Positions) != 1 {
			t.Fatalf("expected 1 PDF position for %s, got %d", it.AnchorText, len(it.Positions))
		}
		if it.AnchorText == "TopTerm" {
			topPos = it.Positions[0]
		} else if it.AnchorText == "BottomTerm" {
			botPos = it.Positions[0]
		}
	}
	if topPos.Page != 1 || botPos.Page != 1 {
		t.Fatalf("expected page 1 positions, got top=%+v bot=%+v", topPos, botPos)
	}
	if !(topPos.NY < 0.25 && botPos.NY > 0.65 && topPos.NX < botPos.NX) {
		t.Fatalf("unexpected normalized coordinates: top=%+v bot=%+v", topPos, botPos)
	}
}

func TestFilterNonKnowledgeAnchorsAndHTMLStrip(t *testing.T) {
	rawHTML := `<!doctype html><html><head><title>quiz.html</title><script>var btn="加入复习";</script></head><body><header><nav><button>筛选</button><button>上一题</button></nav></header><main><div><span class="tag">需复习</span><button>加入复习</button><button>隐藏答案</button></div><p>题目：TCP 建立连接时三次握手使用 SYN 标志位。</p></main></body></html>`
	cleaned := annotationExtractSource("sub/quiz.html", rawHTML)
	for _, banned := range []string{"筛选", "上一题", "加入复习", "隐藏答案"} {
		if strings.Contains(cleaned, banned) {
			t.Fatalf("cleaned HTML should strip UI chrome %q, got: %s", banned, cleaned)
		}
	}
	if !strings.Contains(cleaned, "三次握手") || !strings.Contains(cleaned, "SYN") {
		t.Fatalf("cleaned HTML lost main content: %s", cleaned)
	}

	for _, noise := range []string{"quiz.html", "quiz", "需复习", "需复习 (12)", "加入复习", "隐藏答案", "筛选", "上一题", "下一题", "第3题"} {
		if !isNonKnowledgeAnchor("sub/quiz.html", noise) {
			t.Fatalf("expected non-knowledge anchor %q to be rejected", noise)
		}
	}
	for _, valid := range []string{"三次握手", "SYN 标志位", "拥塞控制", "W25Q64"} {
		if isNonKnowledgeAnchor("sub/quiz.html", valid) {
			t.Fatalf("expected valid knowledge anchor %q to be kept", valid)
		}
	}

	filtered := stripNoiseAnnotations("sub/quiz.html", []store.DocumentAnnotation{
		{Kind: "visible", AnchorText: "加入复习"},
		{Kind: "doc", AnchorText: "quiz.html"},
		{Kind: "doc", AnchorText: "需复习"},
		{Kind: "visible", AnchorText: "三次握手"},
	})
	if len(filtered) != 1 || filtered[0].AnchorText != "三次握手" {
		t.Fatalf("unexpected filtered annotations: %+v", filtered)
	}
}
