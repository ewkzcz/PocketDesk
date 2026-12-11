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
