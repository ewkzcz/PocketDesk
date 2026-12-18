package httpapi

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"path"
	"strings"
	"sync"
	"time"
	"unicode/utf8"

	"github.com/ewkzcz/pocketdesk/server/internal/config"
	"github.com/ewkzcz/pocketdesk/server/internal/security"
	"github.com/ewkzcz/pocketdesk/server/internal/store"
)

const annoScannedScope = "doc:__scanned__"

type annoFlight struct {
	done chan struct{}
	err  error
}

type annoFlightGroup struct {
	mu sync.Mutex
	m  map[string]*annoFlight
}

func (s *Server) annoFlightStore() *annoFlightGroup {
	s.annoOnce.Do(func() {
		s.annoFlights = &annoFlightGroup{m: map[string]*annoFlight{}}
	})
	return s.annoFlights
}

func (g *annoFlightGroup) run(key string, fn func() error) error {
	g.mu.Lock()
	if f, ok := g.m[key]; ok {
		g.mu.Unlock()
		<-f.done
		return f.err
	}
	f := &annoFlight{done: make(chan struct{})}
	g.m[key] = f
	g.mu.Unlock()

	defer func() {
		g.mu.Lock()
		delete(g.m, key)
		close(f.done)
		g.mu.Unlock()
	}()
	f.err = fn()
	return f.err
}

func docContentHash(text string) string {
	sum := sha256.Sum256([]byte(text))
	return hex.EncodeToString(sum[:8])
}

func filterVisibleAnnotations(rows []store.DocumentAnnotation) ([]store.DocumentAnnotation, bool, string) {
	scanned := false
	chatID := ""
	items := make([]store.DocumentAnnotation, 0, len(rows))
	for _, r := range rows {
		if r.ChatID != "" {
			chatID = r.ChatID
		}
		if r.ScopeKey == annoScannedScope {
			scanned = true
			continue
		}
		if r.Kind == "doc" {
			scanned = true
		}
		items = append(items, r)
	}
	return items, scanned, chatID
}

func stripCodeFence(raw string) string {
	s := strings.TrimSpace(raw)
	if strings.HasPrefix(s, "```") {
		if nl := strings.IndexByte(s, '\n'); nl >= 0 {
			s = s[nl+1:]
		}
		if end := strings.LastIndex(s, "```"); end >= 0 {
			s = s[:end]
		}
	}
	return strings.TrimSpace(s)
}

func extractJSONObject(raw string) string {
	s := stripCodeFence(raw)
	start := strings.IndexByte(s, '{')
	end := strings.LastIndexByte(s, '}')
	if start >= 0 && end > start {
		return s[start : end+1]
	}
	return s
}

func extractJSONArray(raw string) string {
	s := stripCodeFence(raw)
	start := strings.IndexByte(s, '[')
	end := strings.LastIndexByte(s, ']')
	if start >= 0 && end > start {
		return s[start : end+1]
	}
	return s
}

func clampRunes(s string, max int) string {
	s = strings.TrimSpace(s)
	if utf8.RuneCountInString(s) <= max {
		return s
	}
	r := []rune(s)
	return strings.TrimSpace(string(r[:max]))
}

func (s *Server) docAIReady() (config.DocumentAI, *url.URL, error) {
	cfg := s.Cfg.Get().DocumentAI
	endpoint, ok := documentAIEndpoint(cfg.Endpoint)
	if !ok || cfg.Model == "" {
		return cfg, nil, errf(503, "document_ai_not_configured", "请先完成 AI 配置")
	}
	return cfg, endpoint, nil
}

func (s *Server) documentAnnotations(w http.ResponseWriter, r *http.Request) {
	ws, p, err := s.documentLocation(r)
	if err != nil {
		writeErr(w, r, err)
		return
	}
	source, err := readDocumentSource(ws, p)
	if err != nil {
		writeErr(w, r, err)
		return
	}
	hash := docContentHash(source)
	rows, err := s.Store.DocumentAnnotations(r.Context(), ws.ID, p, hash)
	if err != nil {
		writeErr(w, r, err)
		return
	}
	items, scanned, chatID := filterVisibleAnnotations(rows)
	writeJSON(w, http.StatusOK, map[string]any{
		"contentHash": hash,
		"scanned":     scanned,
		"chatId":      chatID,
		"items":       items,
	})
}

func resolveAnnotationSettings(cfg config.DocumentAI, density, modeID, modeName, modePrompt string) (string, int, int, string, string) {
	ac := config.NormalizeAnnotationConfig(cfg.Annotation)
	d := strings.TrimSpace(density)
	if d != "low" && d != "medium" && d != "high" {
		d = ac.Density
	}
	minN, maxN := 18, 30
	switch d {
	case "low":
		minN, maxN = 6, 10
	case "medium":
		minN, maxN = 10, 18
	}
	selID := strings.TrimSpace(modeID)
	if selID == "" {
		selID = ac.ActiveModeID
	}
	mName := strings.TrimSpace(modeName)
	mPrompt := strings.TrimSpace(modePrompt)
	for _, m := range ac.Modes {
		if m.ID == selID {
			if mName == "" {
				mName = m.Name
			}
			if mPrompt == "" {
				mPrompt = m.Prompt
			}
			break
		}
	}
	if mName == "" {
		mName = "专有名词精解"
	}
	if mPrompt == "" {
		mPrompt = "聚焦陌生专有名词、技术缩写、核心术语、协议、寄存器、函数名与关键概念；不要对章节标题或整段大意做空泛总结。"
	}
	return d, minN, maxN, mName, mPrompt
}

const (
	annoExtractConcurrency = 5
	annoChunkRunes         = 6000
)

type extractedAnno struct {
	Anchor   string
	Question string
}

/** collapseSpaces：合并连续空白，用于锚点匹配与去重 */
func collapseSpaces(v string) string {
	return strings.Join(strings.Fields(strings.TrimSpace(v)), " ")
}

/** parseExtractedAnnotations：稳健解析模型返回的批注 JSON，兼容代码块、说明文字与多个对象 */
func parseExtractedAnnotations(raw string) []extractedAnno {
	s := stripCodeFence(raw)
	var out []extractedAnno
	add := func(anchor, question string) {
		anchor = strings.TrimSpace(strings.Trim(anchor, "`\"'“”‘’*_"))
		question = collapseSpaces(question)
		if anchor != "" && question != "" {
			out = append(out, extractedAnno{Anchor: anchor, Question: question})
		}
	}
	parseArray := func(candidate string) bool {
		var arr []struct {
			Anchor   string `json:"anchor"`
			Question string `json:"question"`
		}
		if json.Unmarshal([]byte(candidate), &arr) != nil {
			return false
		}
		for _, it := range arr {
			add(it.Anchor, it.Question)
		}
		return true
	}
	if arr := extractJSONArray(s); parseArray(arr) {
		return out
	}
	if start, end := strings.IndexByte(s, '['), strings.LastIndexByte(s, ']'); start >= 0 && end > start && parseArray(s[start:end+1]) {
		return out
	}
	// 兼容模型只输出对象数组片段或单个对象的情况：逐个提取平衡的 JSON 对象
	depth, inStr, esc, start := 0, false, false, -1
	for i := 0; i < len(s); i++ {
		c := s[i]
		if inStr {
			if esc {
				esc = false
			} else if c == '\\' {
				esc = true
			} else if c == '"' {
				inStr = false
			}
			continue
		}
		switch c {
		case '"':
			inStr = true
		case '{':
			if depth == 0 {
				start = i
			}
			depth++
		case '}':
			if depth > 0 {
				depth--
				if depth == 0 && start >= 0 {
					var obj struct {
						Anchor   string `json:"anchor"`
						Question string `json:"question"`
					}
					if json.Unmarshal([]byte(s[start:i+1]), &obj) == nil {
						add(obj.Anchor, obj.Question)
					}
				}
			}
		}
	}
	return out
}

/** splitAnnotationChunks：按段落/行边界把文档拆成适合并发生成的若干段（单段过大时按字符切分） */
func splitAnnotationChunks(source string, maxRunes int) []string {
	if maxRunes <= 0 {
		maxRunes = annoChunkRunes
	}
	text := strings.ReplaceAll(source, "\r\n", "\n")
	text = strings.ReplaceAll(text, "\r", "\n")
	lines := strings.Split(text, "\n")
	var chunks []string
	var cur strings.Builder
	curRunes := 0
	flush := func() {
		v := strings.TrimSpace(cur.String())
		if v != "" {
			chunks = append(chunks, v)
		}
		cur.Reset()
		curRunes = 0
	}
	for _, line := range lines {
		lr := utf8.RuneCountInString(line)
		if lr > maxRunes {
			flush()
			r := []rune(line)
			for len(r) > 0 {
				n := maxRunes
				if len(r) < n {
					n = len(r)
				}
				chunks = append(chunks, strings.TrimSpace(string(r[:n])))
				r = r[n:]
			}
			continue
		}
		if curRunes > 0 && curRunes+lr+1 > maxRunes {
			flush()
		}
		if cur.Len() > 0 {
			cur.WriteByte('\n')
			curRunes++
		}
		cur.WriteString(line)
		curRunes += lr
	}
	flush()
	if len(chunks) == 0 && strings.TrimSpace(source) != "" {
		chunks = append(chunks, strings.TrimSpace(source))
	}
	return chunks
}

/** documentHeadingsHint：提取少量标题作为分段生成时的文档基础信息 */
func documentHeadingsHint(source string) string {
	var hs []string
	for _, line := range strings.Split(strings.ReplaceAll(source, "\r\n", "\n"), "\n") {
		t := strings.TrimSpace(line)
		if strings.HasPrefix(t, "#") {
			h := strings.TrimSpace(strings.TrimLeft(t, "#"))
			if h != "" {
				hs = append(hs, h)
			}
		}
		if len(hs) >= 10 {
			break
		}
	}
	if len(hs) == 0 {
		return "（无显式标题）"
	}
	return strings.Join(hs, " / ")
}

/** extractAnnotationsFromChunk：只发送当前段与文档基础信息，生成该段的批注词条 */
func extractAnnotationsFromChunk(ctx context.Context, endpoint *url.URL, cfg config.DocumentAI, docName, headingsHint, chunk string, idx, total, minC, maxC int, modeName, modePrompt string) ([]extractedAnno, error) {
	prompt := fmt.Sprintf(`请执行「AI 增强阅读」全文“你可能想问”词条挖掘（分段并行生成）。
文档名称：%s
文档基础信息：共 %d 段，当前只处理第 %d 段；当前段内容在下方“当前段”上下文中，请只针对当前段提取，不要臆造其他段落的词条。
文档标题参考：%s
当前模式：【%s】
侧重要求：%s

本段数量目标：从当前段中充分提取 %d 到 %d 个关键批注位置（遇到密集技术文档务必尽可能覆盖其中陌生的专有名词、缩写、寄存器、协议、API、命令、核心术语，不要漏掉重点词条）。
严格遵守以下锚点规范：
1. anchor 必须是当前段中【精确逐字出现】的词或极短术语（建议 2~24 个字符，如 "W25Q64"、"MISO"、"Page Program"、"GPIO_Init"），严禁照搬整句、严禁对章节标题写大段总结！
2. 代码块（如函数名、宏定义、寄存器名、命令行参数）、表格、列表、正文里的专有名词均可提取，不要限制区域。
3. question 要直击本质，围绕该名词提出 1 到 3 个连贯问题：优先问“是什么？”，再搭配“怎么样？为什么？怎么做？在本实验或本文里有什么用？”等补充问法；允许包含多个问号（例如“USB TTL 是什么？在本实验里有什么用？”），写成一段简短提问（总字数不超过 80 字），同一个名词的多个问法放在同一个 question 里，不要拆成多个词条。

严格只输出 JSON 数组，不要输出任何额外说明或 Markdown 包装：
[{"anchor":"当前段中精确专有名词","question":"可含 1～3 个连贯问题（优先是什么，可接为什么/怎么做/有什么用），不超过80字"}]`, docName, total, idx+1, headingsHint, modeName, modePrompt, minC, maxC)
	turn, err := askDocumentModelWithPrompt(ctx, endpoint, cfg, docName, chunk, nil, prompt, "你是一个精准高密度的文档增强阅读助手。只输出合法 JSON 数组。", nil)
	if err != nil {
		return nil, err
	}
	items := parseExtractedAnnotations(turn.Answer)
	// 只保留确实出现在当前段内的锚点，避免模型补全改写导致正文定位失败
	normChunk := strings.ToLower(collapseSpaces(chunk))
	kept := items[:0]
	for _, it := range items {
		a := collapseSpaces(it.Anchor)
		if a == "" {
			continue
		}
		if !strings.Contains(normChunk, strings.ToLower(a)) {
			continue
		}
		kept = append(kept, extractedAnno{Anchor: clampRunes(a, 80), Question: clampRunes(it.Question, 100)})
	}
	if len(kept) > maxC {
		kept = kept[:maxC]
	}
	return kept, nil
}

/** extractAnnotationsChunked：拆分文档并以默认 5 并发同时生成批注，合并去重后保持段落顺序 */
func extractAnnotationsChunked(ctx context.Context, endpoint *url.URL, cfg config.DocumentAI, docName, source, modeName, modePrompt string, minN, maxN int) ([]extractedAnno, error) {
	chunks := splitAnnotationChunks(source, annoChunkRunes)
	if len(chunks) == 0 {
		return nil, nil
	}
	n := len(chunks)
	results := make([][]extractedAnno, n)
	errs := make([]error, n)
	sem := make(chan struct{}, annoExtractConcurrency)
	var wg sync.WaitGroup
	headings := documentHeadingsHint(source)
	for i := range chunks {
		i := i
		wg.Add(1)
		go func() {
			defer wg.Done()
			sem <- struct{}{}
			defer func() { <-sem }()
			minC := minN / n
			if minN%n > i {
				minC++
			}
			if minC < 1 {
				minC = 1
			}
			maxC := maxN / n
			if maxN%n > i {
				maxC++
			}
			if maxC < minC {
				maxC = minC
			}
			items, err := extractAnnotationsFromChunk(ctx, endpoint, cfg, docName, headings, chunks[i], i, n, minC, maxC, modeName, modePrompt)
			if err != nil {
				errs[i] = err
				return
			}
			results[i] = items
		}()
	}
	wg.Wait()
	// 合并：按轮转顺序交替取各段结果，避免只截断末尾段；按规范化锚点去重
	merged := make([]extractedAnno, 0, maxN)
	seenAnchors := map[string]bool{}
	success := 0
	var firstErr error
	for i := 0; i < n; i++ {
		if errs[i] == nil {
			success++
		} else if firstErr == nil {
			firstErr = errs[i]
		}
	}
	if success == 0 && firstErr != nil {
		return nil, firstErr
	}
	for round := 0; len(merged) < maxN; round++ {
		added := false
		for i := 0; i < n && len(merged) < maxN; i++ {
			if round >= len(results[i]) {
				continue
			}
			added = true
			it := results[i][round]
			key := strings.ToLower(collapseSpaces(it.Anchor))
			if key == "" || seenAnchors[key] {
				continue
			}
			seenAnchors[key] = true
			merged = append(merged, it)
		}
		if !added {
			break
		}
	}
	return merged, nil
}

func (s *Server) documentAnnotationsExtract(w http.ResponseWriter, r *http.Request) {
	ws, p, err := s.documentLocation(r)
	if err != nil {
		writeErr(w, r, err)
		return
	}
	var in struct {
		Force      bool   `json:"force"`
		Density    string `json:"density"`
		ModeID     string `json:"modeId"`
		ModeName   string `json:"modeName"`
		ModePrompt string `json:"modePrompt"`
	}
	if raw, err := io.ReadAll(io.LimitReader(r.Body, 32<<10)); err == nil && len(strings.TrimSpace(string(raw))) > 0 {
		_ = json.Unmarshal(raw, &in)
	}
	source, err := readDocumentSource(ws, p)
	if err != nil {
		writeErr(w, r, err)
		return
	}
	hash := docContentHash(source)
	ctx := r.Context()
	if in.Force {
		_ = s.Store.DeleteDocumentAnnotationsByKind(ctx, ws.ID, p, hash, "doc", "meta")
	} else {
		rows, err := s.Store.DocumentAnnotations(ctx, ws.ID, p, hash)
		if err != nil {
			writeErr(w, r, err)
			return
		}
		if items, scanned, chatID := filterVisibleAnnotations(rows); scanned {
			writeJSON(w, http.StatusOK, map[string]any{
				"contentHash": hash,
				"scanned":     true,
				"cached":      true,
				"chatId":      chatID,
				"items":       items,
			})
			return
		}
	}
	cfg, endpoint, err := s.docAIReady()
	if err != nil {
		writeErr(w, r, err)
		return
	}
	_, minN, maxN, modeName, modePrompt := resolveAnnotationSettings(cfg, in.Density, in.ModeID, in.ModeName, in.ModePrompt)

	key := ws.ID + "\x00" + p + "\x00" + hash + "\x00extract"
	err = s.annoFlightStore().run(key, func() error {
		if !in.Force {
			rows2, err := s.Store.DocumentAnnotations(context.Background(), ws.ID, p, hash)
			if err == nil {
				if _, scanned, _ := filterVisibleAnnotations(rows2); scanned {
					return nil
				}
			}
		}
		bgCtx, cancel := context.WithTimeout(context.Background(), 110*time.Second)
		defer cancel()
		extracted, err := extractAnnotationsChunked(bgCtx, endpoint, cfg, path.Base(p), source, modeName, modePrompt, minN, maxN)
		if err != nil {
			return err
		}
		bg := context.Background()
		_, _ = s.Store.SaveDocumentAnnotation(bg, store.DocumentAnnotation{
			ID:          security.NewID(),
			WorkspaceID: ws.ID,
			Path:        p,
			ContentHash: hash,
			ScopeKey:    annoScannedScope,
			Kind:        "meta",
		})
		for _, item := range extracted {
			anchor := clampRunes(item.Anchor, 80)
			question := clampRunes(item.Question, 100)
			if anchor == "" || question == "" {
				continue
			}
			scopeKey := "doc:" + docContentHash(anchor+"|"+question)
			_, _ = s.Store.SaveDocumentAnnotation(bg, store.DocumentAnnotation{
				ID:          security.NewID(),
				WorkspaceID: ws.ID,
				Path:        p,
				ContentHash: hash,
				ScopeKey:    scopeKey,
				Kind:        "doc",
				AnchorText:  anchor,
				Question:    question,
			})
		}
		return nil
	})
	if err != nil {
		writeErr(w, r, err)
		return
	}
	rows, err := s.Store.DocumentAnnotations(ctx, ws.ID, p, hash)
	if err != nil {
		writeErr(w, r, err)
		return
	}
	items, scanned, chatID := filterVisibleAnnotations(rows)
	s.notifyDocumentAnnotations(ws.ID, p)
	writeJSON(w, http.StatusOK, map[string]any{
		"contentHash": hash,
		"scanned":     scanned,
		"cached":      false,
		"chatId":      chatID,
		"items":       items,
	})
}

func (s *Server) documentAnnotationAnswer(w http.ResponseWriter, r *http.Request) {
	ws, p, err := s.documentLocation(r)
	if err != nil {
		writeErr(w, r, err)
		return
	}
	var in struct {
		ID string `json:"id"`
	}
	if err := readJSON(r, &in); err != nil {
		writeErr(w, r, err)
		return
	}
	ctx := r.Context()
	item, err := s.Store.DocumentAnnotation(ctx, ws.ID, p, strings.TrimSpace(in.ID))
	if err != nil {
		writeErr(w, r, err)
		return
	}
	if strings.TrimSpace(item.Answer) != "" {
		writeJSON(w, http.StatusOK, item)
		return
	}
	cfg, endpoint, err := s.docAIReady()
	if err != nil {
		writeErr(w, r, err)
		return
	}
	source, err := readDocumentSource(ws, p)
	if err != nil {
		writeErr(w, r, err)
		return
	}

	err = s.annoFlightStore().run("ans:"+item.ID, func() error {
		cur, err := s.Store.DocumentAnnotation(context.Background(), ws.ID, p, item.ID)
		if err == nil && strings.TrimSpace(cur.Answer) != "" {
			item = cur
			return nil
		}
		_, _, _, modeName, modePrompt := resolveAnnotationSettings(cfg, "", "", "", "")
		prompt := "针对文档中的专有名词/片段：\n「" + item.AnchorText + "」\n\n问题：" + item.Question +
			"\n\n请按增强阅读模式【" + modeName + "】（" + modePrompt + "）用简短有力、直击要点的方式给出解答（不超过220字），讲清它是什么以及在此文档中的作用，不要空泛套话；再给出 2 个可继续追问的问题标题（仅标题，不要提前回答）。" +
			"\n严格只输出 JSON：{\"answer\":\"简短解答\",\"followUps\":[\"可能追问1\",\"可能追问2\"]}"
		bgCtx, cancel := context.WithTimeout(context.Background(), 90*time.Second)
		defer cancel()
		turn, err := askDocumentModelWithPrompt(bgCtx, endpoint, cfg, path.Base(p), source, nil, prompt, "你是一个精准凝练的文档增强阅读助手。回答必须简短有力，只输出合法 JSON。", nil)
		if err != nil {
			return err
		}
		var parsed struct {
			Answer    string   `json:"answer"`
			FollowUps []string `json:"followUps"`
		}
		ans := ""
		var fus []store.AnnotationFollowUp
		if json.Unmarshal([]byte(extractJSONObject(turn.Answer)), &parsed) == nil && strings.TrimSpace(parsed.Answer) != "" {
			ans = strings.TrimSpace(parsed.Answer)
			for _, f := range parsed.FollowUps {
				fq := clampRunes(f, 50)
				if fq != "" {
					fus = append(fus, store.AnnotationFollowUp{Question: fq})
				}
				if len(fus) >= 2 {
					break
				}
			}
		} else {
			ans = clampRunes(turn.Answer, 400)
		}
		bg := context.Background()
		chatID, _ := s.Store.RecordAnnotationTurn(bg, ws.ID, p, item.ChatID, security.NewID(), store.DocumentTurn{
			Question:  "【AI增强阅读】" + clampRunes(item.AnchorText, 60) + "\n" + item.Question,
			Answer:    ans,
			Reasoning: turn.Reasoning,
		})
		item.Answer = ans
		item.FollowUps = fus
		if chatID != "" {
			item.ChatID = chatID
		}
		saved, err := s.Store.SaveDocumentAnnotation(bg, item)
		if err != nil {
			return err
		}
		item = saved
		return nil
	})
	if err != nil {
		writeErr(w, r, err)
		return
	}
	s.notifyDocumentAnnotations(ws.ID, p)
	writeJSON(w, http.StatusOK, item)
}

func (s *Server) documentAnnotationContext(w http.ResponseWriter, r *http.Request) {
	ws, p, err := s.documentLocation(r)
	if err != nil {
		writeErr(w, r, err)
		return
	}
	var in struct {
		AnchorText    string `json:"anchorText"`
		ContextBefore string `json:"contextBefore"`
		ContextAfter  string `json:"contextAfter"`
	}
	if err := readJSON(r, &in); err != nil {
		writeErr(w, r, err)
		return
	}
	anchor := clampRunes(in.AnchorText, 400)
	if anchor == "" {
		writeErr(w, r, errf(400, "invalid_anchor", "请选择要解读的内容"))
		return
	}
	before := clampRunes(in.ContextBefore, 400)
	after := clampRunes(in.ContextAfter, 400)
	source, err := readDocumentSource(ws, p)
	if err != nil {
		writeErr(w, r, err)
		return
	}
	hash := docContentHash(source)
	scopeKey := "line:" + docContentHash(anchor)
	ctx := r.Context()
	if existing, err := s.Store.DocumentAnnotationByScope(ctx, ws.ID, p, hash, scopeKey); err == nil && existing.Answer != "" {
		writeJSON(w, http.StatusOK, existing)
		return
	}
	cfg, endpoint, err := s.docAIReady()
	if err != nil {
		writeErr(w, r, err)
		return
	}

	var result store.DocumentAnnotation
	flightKey := ws.ID + "\x00" + p + "\x00" + hash + "\x00" + scopeKey
	err = s.annoFlightStore().run(flightKey, func() error {
		if existing, err := s.Store.DocumentAnnotationByScope(context.Background(), ws.ID, p, hash, scopeKey); err == nil && existing.Answer != "" {
			result = existing
			return nil
		}
		var ctxBuf strings.Builder
		if before != "" {
			ctxBuf.WriteString("【上文】\n" + before + "\n\n")
		}
		ctxBuf.WriteString("【重点片段】\n" + anchor + "\n")
		if after != "" {
			ctxBuf.WriteString("\n【下文】\n" + after + "\n")
		}
		_, _, _, modeName, modePrompt := resolveAnnotationSettings(cfg, "", "", "", "")
		prompt := ctxBuf.String() + "\n请结合上下文，按增强阅读模式【" + modeName + "】（" + modePrompt + "）对「重点片段」中的关键专有名词或难点进行快速解读：围绕核心名词提炼 1 到 3 个连贯问题（优先“是什么？”，可搭配“怎么样？为什么？怎么做？在这里有什么用？”，允许包含多个问号，总字数不超过80字），给出简短有力的解读答案（不超过220字），再给出2个可能追问的问题标题（仅标题）。\n严格只输出 JSON：{\"question\":\"问题\",\"answer\":\"简短解读\",\"followUps\":[\"追问1\",\"追问2\"]}"
		bgCtx, cancel := context.WithTimeout(context.Background(), 90*time.Second)
		defer cancel()
		turn, err := askDocumentModelWithPrompt(bgCtx, endpoint, cfg, path.Base(p), source, nil, prompt, "你是一个精准凝练的文档增强阅读助手。输出必须简短有力，只输出合法 JSON。", nil)
		if err != nil {
			return err
		}
		var parsed struct {
			Question  string   `json:"question"`
			Answer    string   `json:"answer"`
			FollowUps []string `json:"followUps"`
		}
		q := "这段内容的核心含义是什么？"
		ans := ""
		var fus []store.AnnotationFollowUp
		if json.Unmarshal([]byte(extractJSONObject(turn.Answer)), &parsed) == nil && strings.TrimSpace(parsed.Answer) != "" {
			if strings.TrimSpace(parsed.Question) != "" {
				q = clampRunes(parsed.Question, 60)
			}
			ans = strings.TrimSpace(parsed.Answer)
			for _, f := range parsed.FollowUps {
				fq := clampRunes(f, 50)
				if fq != "" {
					fus = append(fus, store.AnnotationFollowUp{Question: fq})
				}
				if len(fus) >= 2 {
					break
				}
			}
		} else {
			ans = clampRunes(turn.Answer, 400)
		}
		bg := context.Background()
		chatID, _ := s.Store.RecordAnnotationTurn(bg, ws.ID, p, "", security.NewID(), store.DocumentTurn{
			Question:  "【定点解读】" + clampRunes(anchor, 80) + "\n" + q,
			Answer:    ans,
			Reasoning: turn.Reasoning,
		})
		saved, err := s.Store.SaveDocumentAnnotation(bg, store.DocumentAnnotation{
			ID:            security.NewID(),
			WorkspaceID:   ws.ID,
			Path:          p,
			ContentHash:   hash,
			ScopeKey:      scopeKey,
			Kind:          "line",
			AnchorText:    anchor,
			ContextBefore: before,
			ContextAfter:  after,
			Question:      q,
			Answer:        ans,
			FollowUps:     fus,
			ChatID:        chatID,
		})
		if err != nil {
			return err
		}
		result = saved
		return nil
	})
	if err != nil {
		writeErr(w, r, err)
		return
	}
	s.notifyDocumentAnnotations(ws.ID, p)
	writeJSON(w, http.StatusOK, result)
}

func (s *Server) documentAnnotationFollowUp(w http.ResponseWriter, r *http.Request) {
	ws, p, err := s.documentLocation(r)
	if err != nil {
		writeErr(w, r, err)
		return
	}
	var in struct {
		ID       string `json:"id"`
		Index    int    `json:"index"`
		Question string `json:"question"`
	}
	if err := readJSON(r, &in); err != nil {
		writeErr(w, r, err)
		return
	}
	ctx := r.Context()
	item, err := s.Store.DocumentAnnotation(ctx, ws.ID, p, strings.TrimSpace(in.ID))
	if err != nil {
		writeErr(w, r, err)
		return
	}
	if in.Index < 0 || in.Index >= len(item.FollowUps) {
		if strings.TrimSpace(in.Question) == "" {
			writeErr(w, r, errf(400, "invalid_followup", "无效的追问条目"))
			return
		}
		item.FollowUps = append(item.FollowUps, store.AnnotationFollowUp{Question: clampRunes(in.Question, 60)})
		in.Index = len(item.FollowUps) - 1
	}
	if strings.TrimSpace(item.FollowUps[in.Index].Answer) != "" {
		writeJSON(w, http.StatusOK, item)
		return
	}
	cfg, endpoint, err := s.docAIReady()
	if err != nil {
		writeErr(w, r, err)
		return
	}
	source, err := readDocumentSource(ws, p)
	if err != nil {
		writeErr(w, r, err)
		return
	}

	err = s.annoFlightStore().run("fu:"+item.ID+":"+string(rune('0'+in.Index)), func() error {
		cur, err := s.Store.DocumentAnnotation(context.Background(), ws.ID, p, item.ID)
		if err == nil && in.Index < len(cur.FollowUps) && strings.TrimSpace(cur.FollowUps[in.Index].Answer) != "" {
			item = cur
			return nil
		}
		fuQ := item.FollowUps[in.Index].Question
		prompt := "针对文档片段「" + item.AnchorText + "」：\n原问题：" + item.Question + "\n原回答：" + item.Answer +
			"\n\n用户同意继续追问：" + fuQ + "\n请用简短有力、清晰的语言直接回答这个追问（不超过260字）。"
		bgCtx, cancel := context.WithTimeout(context.Background(), 90*time.Second)
		defer cancel()
		turn, err := askDocumentModelWithPrompt(bgCtx, endpoint, cfg, path.Base(p), source, nil, prompt, "你是一个精准凝练的文档学习助手。回答必须简短有力、重点突出。", nil)
		if err != nil {
			return err
		}
		ans := strings.TrimSpace(turn.Answer)
		bg := context.Background()
		chatID, _ := s.Store.RecordAnnotationTurn(bg, ws.ID, p, item.ChatID, security.NewID(), store.DocumentTurn{
			Question:  "【AI增强阅读追问】" + fuQ,
			Answer:    ans,
			Reasoning: turn.Reasoning,
		})
		item.FollowUps[in.Index].Answer = ans
		if chatID != "" {
			item.ChatID = chatID
		}
		saved, err := s.Store.SaveDocumentAnnotation(bg, item)
		if err != nil {
			return err
		}
		item = saved
		return nil
	})
	if err != nil {
		writeErr(w, r, err)
		return
	}
	s.notifyDocumentAnnotations(ws.ID, p)
	writeJSON(w, http.StatusOK, item)
}

/** documentAnnotationSave：手机端直连模型生成批注后回写服务端缓存与会话记录 */
func (s *Server) documentAnnotationSave(w http.ResponseWriter, r *http.Request) {
	ws, p, err := s.documentLocation(r)
	if err != nil {
		writeErr(w, r, err)
		return
	}
	var in struct {
		Scanned     bool                       `json:"scanned"`
		ContentHash string                     `json:"contentHash"`
		Items       []store.DocumentAnnotation `json:"items"`
		Turn        *store.DocumentTurn        `json:"turn"`
	}
	if err := readJSON(r, &in); err != nil {
		writeErr(w, r, err)
		return
	}
	source, err := readDocumentSource(ws, p)
	if err != nil {
		writeErr(w, r, err)
		return
	}
	hash := in.ContentHash
	if hash == "" {
		hash = docContentHash(source)
	}
	ctx := r.Context()
	if in.Scanned {
		_, _ = s.Store.SaveDocumentAnnotation(ctx, store.DocumentAnnotation{
			ID:          security.NewID(),
			WorkspaceID: ws.ID,
			Path:        p,
			ContentHash: hash,
			ScopeKey:    annoScannedScope,
			Kind:        "meta",
		})
	}
	chatID := ""
	if in.Turn != nil && strings.TrimSpace(in.Turn.Answer) != "" {
		chatID, _ = s.Store.RecordAnnotationTurn(ctx, ws.ID, p, "", security.NewID(), *in.Turn)
	}
	for _, it := range in.Items {
		if it.ID == "" {
			it.ID = security.NewID()
		}
		it.WorkspaceID = ws.ID
		it.Path = p
		it.ContentHash = hash
		if it.ScopeKey == "" {
			it.ScopeKey = it.Kind + ":" + docContentHash(it.AnchorText+"|"+it.Question)
		}
		if chatID != "" && it.ChatID == "" {
			it.ChatID = chatID
		}
		_, _ = s.Store.SaveDocumentAnnotation(ctx, it)
	}
	rows, err := s.Store.DocumentAnnotations(ctx, ws.ID, p, hash)
	if err != nil {
		writeErr(w, r, err)
		return
	}
	items, scanned, outChatID := filterVisibleAnnotations(rows)
	s.notifyDocumentAnnotations(ws.ID, p)
	writeJSON(w, http.StatusOK, map[string]any{
		"contentHash": hash,
		"scanned":     scanned,
		"chatId":      outChatID,
		"items":       items,
	})
}

/** documentAIAskText：手机本地文件（不经过电脑端工作区）直接提交文本做 AI 文档问答 */
func (s *Server) documentAIAskText(w http.ResponseWriter, r *http.Request) {
	var in struct {
		Name         string               `json:"name"`
		Source       string               `json:"source"`
		Question     string               `json:"question"`
		SystemPrompt string               `json:"systemPrompt"`
		History      []store.DocumentTurn `json:"history"`
	}
	if err := readJSON(r, &in); err != nil {
		writeErr(w, r, err)
		return
	}
	in.Question = strings.TrimSpace(in.Question)
	if in.Question == "" || utf8.RuneCountInString(in.Question) > 4000 {
		writeErr(w, r, errf(400, "invalid_question", "问题须为 1 到 4000 个字符"))
		return
	}
	in.Name = clampRunes(in.Name, 200)
	if in.Name == "" {
		in.Name = "document.txt"
	}
	if utf8.RuneCountInString(in.Source) > 600000 {
		in.Source = clampRunes(in.Source, 600000)
	}
	if len(in.History) > config.MaxContextTurns {
		in.History = in.History[len(in.History)-config.MaxContextTurns:]
	}
	cfg, endpoint, err := s.docAIReady()
	if err != nil {
		writeErr(w, r, err)
		return
	}
	ctx, cancel := context.WithTimeout(r.Context(), 150*time.Second)
	defer cancel()
	turn, err := askDocumentModelWithPrompt(ctx, endpoint, cfg, in.Name, in.Source, in.History, in.Question, in.SystemPrompt, nil)
	if err != nil {
		writeErr(w, r, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{
		"question":  in.Question,
		"answer":    turn.Answer,
		"reasoning": turn.Reasoning,
	})
}

/** notifyDocumentAnnotations：AI 增强阅读内容更新后通知各端同步刷新 */
func (s *Server) notifyDocumentAnnotations(wsID, p string) {
	s.Hub.PublishGlobal("doc.annotations", map[string]string{"workspaceId": wsID, "path": p})
}
