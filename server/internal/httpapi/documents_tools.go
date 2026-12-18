package httpapi

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"net/url"
	"path"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/ewkzcz/pocketdesk/server/internal/config"
	"github.com/ewkzcz/pocketdesk/server/internal/store"
	"github.com/ewkzcz/pocketdesk/server/internal/workspace"
)

const (
	maxDocToolRounds     = 4
	maxDocSiblingReads   = 6
	maxDocSiblingContent = 24 << 10
)

type docToolCall struct {
	ID     string
	CallID string
	Name   string
	Args   string
}

type docToolEnv struct {
	ws          store.Workspace
	currentPath string
	dir         string
	reads       int
}

func newDocToolEnv(ws store.Workspace, currentPath string) *docToolEnv {
	dir := path.Dir(currentPath)
	if dir == "" {
		dir = "."
	}
	return &docToolEnv{ws: ws, currentPath: currentPath, dir: dir}
}

func (e *docToolEnv) listSiblings() string {
	entries, err := workspace.List(e.ws.RootPath, e.dir, workspace.ListOptions{})
	if err != nil {
		b, _ := json.Marshal(map[string]any{"error": "无法读取同目录文件列表"})
		return string(b)
	}
	type item struct {
		Name string `json:"name"`
		Size int64  `json:"size"`
	}
	files := make([]item, 0, len(entries))
	for _, entry := range entries {
		if entry.IsDir || entry.Path == e.currentPath {
			continue
		}
		files = append(files, item{Name: entry.Name, Size: entry.Size})
		if len(files) >= 80 {
			break
		}
	}
	b, _ := json.Marshal(map[string]any{
		"directory": e.dir,
		"current":   path.Base(e.currentPath),
		"files":     files,
	})
	return string(b)
}

func (e *docToolEnv) readSibling(rawName string) (string, string) {
	name := strings.TrimSpace(rawName)
	name = strings.TrimPrefix(name, "./")
	name = strings.TrimPrefix(name, ".\\")
	if name == "" || name == "." || name == ".." || strings.ContainsAny(name, "/\\") {
		b, _ := json.Marshal(map[string]any{"error": "仅支持读取同目录下的文件名"})
		return string(b), ""
	}
	if e.reads >= maxDocSiblingReads {
		b, _ := json.Marshal(map[string]any{"error": "单轮最多读取 6 个同目录文档"})
		return string(b), name
	}
	e.reads++
	rel := name
	if e.dir != "." && e.dir != "" {
		rel = path.Join(e.dir, name)
	}
	cleaned, err := workspace.CleanRel(rel)
	if err != nil || cleaned == "." {
		b, _ := json.Marshal(map[string]any{"error": "无效的同目录文件路径"})
		return string(b), name
	}
	text, err := readDocumentSource(e.ws, cleaned)
	if err != nil {
		msg := "无法读取该同目录文档"
		var ae *apiError
		if errors.As(err, &ae) && ae.Message != "" {
			msg = ae.Message
		}
		b, _ := json.Marshal(map[string]any{"filename": name, "error": msg})
		return string(b), name
	}
	if len(text) > maxDocSiblingContent {
		end := maxDocSiblingContent
		for end > 0 && !utf8.RuneStart(text[end]) {
			end--
		}
		text = text[:end] + "\n[Sibling document truncated]"
	}
	b, _ := json.Marshal(map[string]any{"filename": name, "content": text})
	return string(b), name
}

func (e *docToolEnv) exec(name, argsJSON string) (string, string) {
	switch name {
	case "list_sibling_documents":
		return e.listSiblings(), ""
	case "read_sibling_document":
		var args struct {
			Filename string `json:"filename"`
			Path     string `json:"path"`
		}
		_ = json.Unmarshal([]byte(argsJSON), &args)
		target := args.Filename
		if target == "" {
			target = args.Path
		}
		return e.readSibling(target)
	default:
		b, _ := json.Marshal(map[string]any{"error": "未知工具：" + name})
		return string(b), ""
	}
}

func docToolsForFormat(format string) any {
	listSchema := map[string]any{
		"type":                 "object",
		"properties":           map[string]any{},
		"additionalProperties": false,
	}
	readSchema := map[string]any{
		"type": "object",
		"properties": map[string]any{
			"filename": map[string]any{
				"type":        "string",
				"description": "Filename of another document in the same directory.",
			},
		},
		"required":             []string{"filename"},
		"additionalProperties": false,
	}
	switch format {
	case config.DocumentResponses:
		return []map[string]any{
			{
				"type":        "function",
				"name":        "list_sibling_documents",
				"description": "List readable documents in the same directory as the current document.",
				"parameters":  listSchema,
			},
			{
				"type":        "function",
				"name":        "read_sibling_document",
				"description": "Read the text content of a sibling document in the same directory when additional context is needed.",
				"parameters":  readSchema,
			},
		}
	case config.DocumentMessages:
		return []map[string]any{
			{
				"name":         "list_sibling_documents",
				"description":  "List readable documents in the same directory as the current document.",
				"input_schema": map[string]any{"type": "object", "properties": map[string]any{}},
			},
			{
				"name":         "read_sibling_document",
				"description":  "Read the text content of a sibling document in the same directory when additional context is needed.",
				"input_schema": map[string]any{"type": "object", "properties": readSchema["properties"], "required": []string{"filename"}},
			},
		}
	default:
		return []map[string]any{
			{
				"type": "function",
				"function": map[string]any{
					"name":        "list_sibling_documents",
					"description": "List readable documents in the same directory as the current document.",
					"parameters":  listSchema,
				},
			},
			{
				"type": "function",
				"function": map[string]any{
					"name":        "read_sibling_document",
					"description": "Read the text content of a sibling document in the same directory when additional context is needed.",
					"parameters":  readSchema,
				},
			},
		}
	}
}

func askDocumentModelWithTools(
	ctx context.Context,
	endpoint *url.URL,
	cfg config.DocumentAI,
	ws store.Workspace,
	docPath string,
	source string,
	turns []store.DocumentTurn,
	question string,
	chatSystemPrompt string,
	emit func(string, any) error,
) (store.DocumentTurn, error) {
	instructions := resolveDocumentInstructions(cfg.SystemPrompt, chatSystemPrompt)
	baseMsgs := buildDocumentMessages(path.Base(docPath), source, turns, question, cfg)
	env := newDocToolEnv(ws, docPath)
	turn := store.DocumentTurn{Question: question}
	answer, reasoning, err := callConfiguredModelWithTools(ctx, endpoint, cfg, instructions, baseMsgs, env, emit)
	if err != nil {
		return turn, err
	}
	turn.Answer, turn.Reasoning = answer, reasoning
	return turn, nil
}

func buildDocumentMessages(name, source string, turns []store.DocumentTurn, question string, cfg config.DocumentAI) []modelMessage {
	window := turns
	limit := cfg.ContextTurns
	if limit <= 0 {
		limit = config.DefaultContextTurns
	}
	if limit > config.MaxContextTurns {
		limit = config.MaxContextTurns
	}
	if len(window) > limit {
		window = window[len(window)-limit:]
	}
	first := len(window)
	for remaining := 64 << 10; first > 0; {
		t := window[first-1]
		remaining -= len(t.Question) + len(t.Answer)
		if remaining < 0 {
			break
		}
		first--
	}
	messages := []modelMessage{{"user", "Document: " + name + "\n\n" + source}}
	for _, t := range window[first:] {
		messages = append(messages, modelMessage{"user", t.Question}, modelMessage{"assistant", t.Answer})
	}
	return append(messages, modelMessage{"user", question})
}

func callConfiguredModelWithTools(
	ctx context.Context,
	endpoint *url.URL,
	cfg config.DocumentAI,
	instructions string,
	baseMessages []modelMessage,
	env *docToolEnv,
	emit func(string, any) error,
) (string, string, error) {
	if env == nil {
		return callConfiguredModel(ctx, endpoint, cfg, instructions, baseMessages, emit)
	}
	rawMsgs := make([]map[string]any, 0, len(baseMessages)+8)
	for _, m := range baseMessages {
		rawMsgs = append(rawMsgs, map[string]any{"role": m.Role, "content": m.Content})
	}
	tools := docToolsForFormat(cfg.APIFormat())
	var reasoningAll strings.Builder

	for round := 0; round <= maxDocToolRounds; round++ {
		useTools := tools
		if round >= maxDocToolRounds {
			useTools = nil
		}
		ans, reas, calls, statusCode, err := callModelPayload(ctx, endpoint, cfg, instructions, rawMsgs, useTools, emit)
		if err != nil && round == 0 && (statusCode == http.StatusBadRequest || statusCode == http.StatusUnprocessableEntity) {
			// 某些中转或简化接口不支持 tools 字段，自动回退为无工具纯问答
			return callConfiguredModel(ctx, endpoint, cfg, instructions, baseMessages, emit)
		}
		if err != nil {
			return "", "", err
		}
		if reas != "" {
			if reasoningAll.Len() > 0 {
				reasoningAll.WriteString("\n\n")
			}
			reasoningAll.WriteString(reas)
		}
		if len(calls) == 0 {
			return ans, reasoningAll.String(), nil
		}
		switch cfg.APIFormat() {
		case config.DocumentResponses:
			for _, tc := range calls {
				rawMsgs = append(rawMsgs, map[string]any{
					"type":      "function_call",
					"call_id":   tc.CallID,
					"name":      tc.Name,
					"arguments": tc.Args,
				})
				out, fname := env.exec(tc.Name, tc.Args)
				if emit != nil {
					_ = emit("tool", map[string]string{"name": tc.Name, "filename": fname})
				}
				rawMsgs = append(rawMsgs, map[string]any{
					"type":    "function_call_output",
					"call_id": tc.CallID,
					"output":  out,
				})
			}
		case config.DocumentMessages:
			assistantBlocks := make([]map[string]any, 0, len(calls)+1)
			if ans != "" {
				assistantBlocks = append(assistantBlocks, map[string]any{"type": "text", "text": ans})
			}
			toolResults := make([]map[string]any, 0, len(calls))
			for _, tc := range calls {
				var inputObj any = map[string]any{}
				if strings.TrimSpace(tc.Args) != "" {
					var parsed any
					if json.Unmarshal([]byte(tc.Args), &parsed) == nil {
						inputObj = parsed
					}
				}
				assistantBlocks = append(assistantBlocks, map[string]any{
					"type":  "tool_use",
					"id":    tc.ID,
					"name":  tc.Name,
					"input": inputObj,
				})
				out, fname := env.exec(tc.Name, tc.Args)
				if emit != nil {
					_ = emit("tool", map[string]string{"name": tc.Name, "filename": fname})
				}
				toolResults = append(toolResults, map[string]any{
					"type":        "tool_result",
					"tool_use_id": tc.ID,
					"content":     out,
				})
			}
			rawMsgs = append(rawMsgs, map[string]any{"role": "assistant", "content": assistantBlocks})
			rawMsgs = append(rawMsgs, map[string]any{"role": "user", "content": toolResults})
		default:
			apiCalls := make([]map[string]any, 0, len(calls))
			for _, tc := range calls {
				apiCalls = append(apiCalls, map[string]any{
					"id":   tc.ID,
					"type": "function",
					"function": map[string]any{
						"name":      tc.Name,
						"arguments": tc.Args,
					},
				})
			}
			assistantMsg := map[string]any{"role": "assistant", "tool_calls": apiCalls}
			if ans != "" {
				assistantMsg["content"] = ans
			}
			rawMsgs = append(rawMsgs, assistantMsg)
			for _, tc := range calls {
				out, fname := env.exec(tc.Name, tc.Args)
				if emit != nil {
					_ = emit("tool", map[string]string{"name": tc.Name, "filename": fname})
				}
				rawMsgs = append(rawMsgs, map[string]any{
					"role":         "tool",
					"tool_call_id": tc.ID,
					"content":      out,
				})
			}
		}
	}
	return "", "", documentModelReplyError()
}

func callModelPayload(
	ctx context.Context,
	endpoint *url.URL,
	cfg config.DocumentAI,
	instructions string,
	rawMsgs []map[string]any,
	tools any,
	emit func(string, any) error,
) (string, string, []docToolCall, int, error) {
	for attempt := 0; attempt < 2; attempt++ {
		sawOutput := false
		var wrapped func(string, any) error
		if emit != nil {
			wrapped = func(kind string, value any) error {
				if text, ok := value.(string); ok && text != "" {
					sawOutput = true
				}
				return emit(kind, value)
			}
		}
		ans, reas, calls, statusCode, err := callModelPayloadOnce(ctx, endpoint, cfg, instructions, rawMsgs, tools, wrapped)
		if err == nil {
			return ans, reas, calls, statusCode, nil
		}
		if ctx.Err() != nil {
			return "", "", nil, statusCode, ctx.Err()
		}
		if sawOutput || attempt > 0 || (tools != nil && (statusCode == http.StatusBadRequest || statusCode == http.StatusUnprocessableEntity)) || !retryableDocumentModelError(err) {
			return "", "", nil, statusCode, err
		}
		select {
		case <-ctx.Done():
			return "", "", nil, statusCode, err
		case <-time.After(350 * time.Millisecond):
		}
	}
	return "", "", nil, 0, documentModelReplyError()
}

func callModelPayloadOnce(
	ctx context.Context,
	endpoint *url.URL,
	cfg config.DocumentAI,
	instructions string,
	rawMsgs []map[string]any,
	tools any,
	emit func(string, any) error,
) (string, string, []docToolCall, int, error) {
	data := map[string]any{"model": cfg.Model}
	if emit != nil {
		data["stream"] = true
	}
	switch cfg.APIFormat() {
	case config.DocumentResponses:
		data["input"], data["instructions"], data["store"] = rawMsgs, instructions, false
	case config.DocumentMessages:
		data["messages"], data["system"], data["max_tokens"] = rawMsgs, instructions, 4096
	default:
		msgs := make([]map[string]any, 0, len(rawMsgs)+1)
		msgs = append(msgs, map[string]any{"role": "system", "content": instructions})
		msgs = append(msgs, rawMsgs...)
		data["messages"] = msgs
	}
	if tools != nil {
		data["tools"] = tools
	}
	payload, err := json.Marshal(data)
	if err != nil {
		return "", "", nil, 0, err
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, endpoint.String(), bytes.NewReader(payload))
	if err != nil {
		return "", "", nil, 0, err
	}
	req.Header.Set("Content-Type", "application/json")
	if emit != nil {
		req.Header.Set("Accept", "text/event-stream")
	}
	if cfg.APIFormat() == config.DocumentMessages {
		req.Header.Set("anthropic-version", "2023-06-01")
	}
	if cfg.Key != "" {
		if cfg.APIFormat() == config.DocumentMessages && !cfg.BearerAuth {
			req.Header.Set("x-api-key", cfg.Key)
		} else {
			req.Header.Set("Authorization", "Bearer "+cfg.Key)
		}
	}
	res, err := documentModelClient.Do(req)
	if err != nil {
		if ctx.Err() != nil {
			return "", "", nil, 0, ctx.Err()
		}
		return "", "", nil, 0, errf(502, "document_model_unreachable", "无法连接模型服务")
	}
	defer res.Body.Close()
	if res.StatusCode != http.StatusOK {
		return "", "", nil, res.StatusCode, errf(502, "document_model_error", "文档模型返回 HTTP "+strconv.Itoa(res.StatusCode))
	}
	reader := bufio.NewReader(io.LimitReader(res.Body, 8<<20))
	peek, _ := reader.Peek(512)
	if strings.Contains(strings.ToLower(res.Header.Get("Content-Type")), "text/event-stream") || looksLikeSSE(peek) {
		turn, calls, err := readDocumentModelStreamWithTools(reader, emit)
		if err != nil && ctx.Err() != nil {
			return turn.Answer, turn.Reasoning, calls, res.StatusCode, ctx.Err()
		}
		return turn.Answer, turn.Reasoning, calls, res.StatusCode, err
	}
	bodyBytes, err := io.ReadAll(reader)
	if err != nil {
		return "", "", nil, res.StatusCode, documentModelReplyError()
	}
	var reply documentModelEvent
	if json.Unmarshal(bodyBytes, &reply) != nil {
		return "", "", nil, res.StatusCode, documentModelReplyError()
	}
	calls := extractToolCallsFromBody(bodyBytes)
	rawAnswer, rawReasoning := reply.fullText()
	answer, reasoning := strings.TrimSpace(rawAnswer), strings.TrimSpace(rawReasoning)
	if len(calls) > 0 {
		return answer, reasoning, calls, res.StatusCode, nil
	}
	if answer == "" || len(answer) > maxAnswerBytes || len(reasoning) > maxAnswerBytes {
		return "", "", nil, res.StatusCode, documentModelReplyError()
	}
	return answer, reasoning, nil, res.StatusCode, nil
}

func extractToolCallsFromBody(raw []byte) []docToolCall {
	var parsed struct {
		Choices []struct {
			Message struct {
				ToolCalls []struct {
					ID       string `json:"id"`
					Function struct {
						Name      string `json:"name"`
						Arguments string `json:"arguments"`
					} `json:"function"`
				} `json:"tool_calls"`
			} `json:"message"`
		} `json:"choices"`
		Content []struct {
			Type  string          `json:"type"`
			ID    string          `json:"id"`
			Name  string          `json:"name"`
			Input json.RawMessage `json:"input"`
		} `json:"content"`
		Output []struct {
			Type      string `json:"type"`
			ID        string `json:"id"`
			CallID    string `json:"call_id"`
			Name      string `json:"name"`
			Arguments string `json:"arguments"`
		} `json:"output"`
	}
	if json.Unmarshal(raw, &parsed) != nil {
		return nil
	}
	var calls []docToolCall
	if len(parsed.Choices) > 0 {
		for _, tc := range parsed.Choices[0].Message.ToolCalls {
			if tc.Function.Name != "" {
				calls = append(calls, docToolCall{ID: tc.ID, CallID: tc.ID, Name: tc.Function.Name, Args: tc.Function.Arguments})
			}
		}
	}
	for _, c := range parsed.Content {
		if c.Type == "tool_use" && c.Name != "" {
			calls = append(calls, docToolCall{ID: c.ID, CallID: c.ID, Name: c.Name, Args: string(c.Input)})
		}
	}
	for _, o := range parsed.Output {
		if o.Type == "function_call" && o.Name != "" {
			cid := o.CallID
			if cid == "" {
				cid = o.ID
			}
			calls = append(calls, docToolCall{ID: o.ID, CallID: cid, Name: o.Name, Args: o.Arguments})
		}
	}
	return calls
}

type streamToolAcc struct {
	id     string
	callID string
	name   string
	args   strings.Builder
}

func readDocumentModelStreamWithTools(reader io.Reader, emit func(string, any) error) (store.DocumentTurn, []docToolCall, error) {
	scanner := bufio.NewScanner(io.LimitReader(reader, 8<<20))
	scanner.Buffer(make([]byte, 4096), 1<<20)
	var data, answer, thinking strings.Builder
	var eventName string
	var turn store.DocumentTurn

	openAICalls := map[int]*streamToolAcc{}
	var openAIOrder []int
	respCalls := map[string]*streamToolAcc{}
	var respOrder []string
	anthropicCalls := map[int]*streamToolAcc{}
	var anthropicOrder []int

	add := func(out *strings.Builder, kind, delta string) error {
		if delta == "" {
			return nil
		}
		if out.Len()+len(delta) > maxAnswerBytes {
			return documentModelReplyError()
		}
		out.WriteString(delta)
		if emit != nil {
			return emit(kind, delta)
		}
		return nil
	}

	process := func(payload string) (bool, error) {
		if payload == "" {
			return false, nil
		}
		if payload == "[DONE]" {
			return true, nil
		}
		var rawMap map[string]json.RawMessage
		if json.Unmarshal([]byte(payload), &rawMap) != nil {
			return false, documentModelReplyError()
		}
		var event documentModelEvent
		if json.Unmarshal([]byte(payload), &event) != nil {
			return false, documentModelReplyError()
		}
		if len(event.Error) > 0 && string(event.Error) != "null" {
			return false, documentModelReplyError()
		}
		kind := event.Type
		if kind == "" {
			kind = eventName
		}
		var text, reasoning string
		switch kind {
		case "error", "response.failed", "response.incomplete":
			return false, documentModelReplyError()
		case "response.completed", "message_stop":
			return true, nil
		case "response.output_text.delta", "response.output_text.done":
			_ = json.Unmarshal(event.Delta, &text)
			if text == "" {
				text = string(event.Text)
			}
		case "response.reasoning_summary_text.delta":
			_ = json.Unmarshal(event.Delta, &reasoning)
		case "response.output_item.added":
			var added struct {
				Item struct {
					Type      string `json:"type"`
					ID        string `json:"id"`
					CallID    string `json:"call_id"`
					Name      string `json:"name"`
					Arguments string `json:"arguments"`
				} `json:"item"`
			}
			if json.Unmarshal([]byte(payload), &added) == nil && added.Item.Type == "function_call" {
				key := added.Item.ID
				if key == "" {
					key = added.Item.CallID
				}
				acc := respCalls[key]
				if acc == nil {
					acc = &streamToolAcc{}
					respCalls[key] = acc
					respOrder = append(respOrder, key)
				}
				acc.id = added.Item.ID
				acc.callID = added.Item.CallID
				if acc.callID == "" {
					acc.callID = acc.id
				}
				if added.Item.Name != "" {
					acc.name = added.Item.Name
				}
				if added.Item.Arguments != "" {
					acc.args.WriteString(added.Item.Arguments)
				}
			}
		case "response.function_call_arguments.delta":
			var fdelta struct {
				ItemID string `json:"item_id"`
				Delta  string `json:"delta"`
			}
			if json.Unmarshal([]byte(payload), &fdelta) == nil {
				if acc := respCalls[fdelta.ItemID]; acc != nil {
					acc.args.WriteString(fdelta.Delta)
				}
			}
		case "response.output_item.done":
			var doneItem struct {
				Item struct {
					Type      string `json:"type"`
					ID        string `json:"id"`
					CallID    string `json:"call_id"`
					Name      string `json:"name"`
					Arguments string `json:"arguments"`
				} `json:"item"`
			}
			if json.Unmarshal([]byte(payload), &doneItem) == nil && doneItem.Item.Type == "function_call" {
				key := doneItem.Item.ID
				if key == "" {
					key = doneItem.Item.CallID
				}
				acc := respCalls[key]
				if acc == nil {
					acc = &streamToolAcc{}
					respCalls[key] = acc
					respOrder = append(respOrder, key)
				}
				acc.id = doneItem.Item.ID
				acc.callID = doneItem.Item.CallID
				if acc.callID == "" {
					acc.callID = acc.id
				}
				if doneItem.Item.Name != "" {
					acc.name = doneItem.Item.Name
				}
				if doneItem.Item.Arguments != "" && acc.args.Len() == 0 {
					acc.args.WriteString(doneItem.Item.Arguments)
				}
			}
		case "content_block_start":
			var cbs struct {
				Index        int `json:"index"`
				ContentBlock struct {
					Type string `json:"type"`
					ID   string `json:"id"`
					Name string `json:"name"`
					Text string `json:"text"`
				} `json:"content_block"`
			}
			if json.Unmarshal([]byte(payload), &cbs) == nil {
				if cbs.ContentBlock.Type == "text" {
					text = cbs.ContentBlock.Text
				} else if cbs.ContentBlock.Type == "tool_use" {
					acc := anthropicCalls[cbs.Index]
					if acc == nil {
						acc = &streamToolAcc{}
						anthropicCalls[cbs.Index] = acc
						anthropicOrder = append(anthropicOrder, cbs.Index)
					}
					acc.id = cbs.ContentBlock.ID
					acc.callID = cbs.ContentBlock.ID
					acc.name = cbs.ContentBlock.Name
				}
			}
		case "content_block_delta":
			var cbd struct {
				Index int `json:"index"`
				Delta struct {
					Type        string `json:"type"`
					Text        string `json:"text"`
					Thinking    string `json:"thinking"`
					PartialJSON string `json:"partial_json"`
				} `json:"delta"`
			}
			if json.Unmarshal([]byte(payload), &cbd) == nil {
				switch cbd.Delta.Type {
				case "text_delta":
					text = cbd.Delta.Text
				case "thinking_delta":
					reasoning = cbd.Delta.Thinking
				case "input_json_delta":
					if acc := anthropicCalls[cbd.Index]; acc != nil {
						acc.args.WriteString(cbd.Delta.PartialJSON)
					}
				}
			}
		default:
			if len(event.Choices) > 0 {
				c := event.Choices[0]
				text = string(c.Delta.Content)
				reasoning = string(c.Delta.Reasoning)
				if text == "" {
					text = string(c.Text)
				}
			}
			var oa struct {
				Choices []struct {
					Delta struct {
						ToolCalls []struct {
							Index    int    `json:"index"`
							ID       string `json:"id"`
							Function struct {
								Name      string `json:"name"`
								Arguments string `json:"arguments"`
							} `json:"function"`
						} `json:"tool_calls"`
					} `json:"delta"`
				} `json:"choices"`
			}
			if json.Unmarshal([]byte(payload), &oa) == nil && len(oa.Choices) > 0 {
				for _, tc := range oa.Choices[0].Delta.ToolCalls {
					acc := openAICalls[tc.Index]
					if acc == nil {
						acc = &streamToolAcc{}
						openAICalls[tc.Index] = acc
						openAIOrder = append(openAIOrder, tc.Index)
					}
					if tc.ID != "" {
						acc.id = tc.ID
						acc.callID = tc.ID
					}
					if tc.Function.Name != "" {
						acc.name += tc.Function.Name
					}
					if tc.Function.Arguments != "" {
						acc.args.WriteString(tc.Function.Arguments)
					}
				}
			}
		}
		if err := add(&thinking, "reasoning", reasoning); err != nil {
			return false, err
		}
		if err := add(&answer, "answer", text); err != nil {
			return false, err
		}
		return false, nil
	}

	for scanner.Scan() {
		line := scanner.Text()
		if strings.HasPrefix(line, "event:") {
			eventName = strings.TrimSpace(strings.TrimPrefix(line, "event:"))
			continue
		}
		if value, ok := strings.CutPrefix(line, "data:"); ok {
			if data.Len()+len(value) > 1<<20 {
				return turn, nil, documentModelReplyError()
			}
			if data.Len() > 0 {
				data.WriteByte('\n')
			}
			data.WriteString(strings.TrimPrefix(value, " "))
			continue
		}
		if line != "" || data.Len() == 0 {
			continue
		}
		payload := data.String()
		data.Reset()
		stop, err := process(payload)
		eventName = ""
		if err != nil {
			return turn, nil, err
		}
		if stop {
			break
		}
	}
	if scanner.Err() != nil {
		return turn, nil, documentModelReplyError()
	}
	if data.Len() > 0 {
		if _, err := process(data.String()); err != nil {
			return turn, nil, err
		}
	}
	var calls []docToolCall
	for _, idx := range openAIOrder {
		acc := openAICalls[idx]
		if acc != nil && acc.name != "" {
			calls = append(calls, docToolCall{ID: acc.id, CallID: acc.callID, Name: acc.name, Args: acc.args.String()})
		}
	}
	for _, key := range respOrder {
		acc := respCalls[key]
		if acc != nil && acc.name != "" {
			calls = append(calls, docToolCall{ID: acc.id, CallID: acc.callID, Name: acc.name, Args: acc.args.String()})
		}
	}
	for _, idx := range anthropicOrder {
		acc := anthropicCalls[idx]
		if acc != nil && acc.name != "" {
			calls = append(calls, docToolCall{ID: acc.id, CallID: acc.callID, Name: acc.name, Args: acc.args.String()})
		}
	}
	turn.Answer = strings.TrimSpace(answer.String())
	turn.Reasoning = strings.TrimSpace(thinking.String())
	if len(calls) > 0 {
		return turn, calls, nil
	}
	if turn.Answer == "" {
		return turn, nil, documentModelReplyError()
	}
	return turn, nil, nil
}
