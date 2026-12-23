package httpapi

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"html"
	"io"
	"net/http"
	"net/url"
	"path"
	"regexp"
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

func stripNoiseAnnotations(docPath string, items []store.DocumentAnnotation) []store.DocumentAnnotation {
	out := make([]store.DocumentAnnotation, 0, len(items))
	for _, it := range items {
		if (it.Kind == "doc" || it.Kind == "visible") && isNonKnowledgeAnchor(docPath, it.AnchorText) {
			continue
		}
		out = append(out, it)
	}
	return out
}

var (
	reHTMLComment      = regexp.MustCompile(`<!--[\s\S]*?-->`)
	reHTMLChromeBlocks = []*regexp.Regexp{
		regexp.MustCompile(`(?is)<script\b[^>]*>[\s\S]*?</script>`),
		regexp.MustCompile(`(?is)<style\b[^>]*>[\s\S]*?</style>`),
		regexp.MustCompile(`(?is)<noscript\b[^>]*>[\s\S]*?</noscript>`),
		regexp.MustCompile(`(?is)<template\b[^>]*>[\s\S]*?</template>`),
		regexp.MustCompile(`(?is)<svg\b[^>]*>[\s\S]*?</svg>`),
		regexp.MustCompile(`(?is)<title\b[^>]*>[\s\S]*?</title>`),
		regexp.MustCompile(`(?is)<button\b[^>]*>[\s\S]*?</button>`),
		regexp.MustCompile(`(?is)<nav\b[^>]*>[\s\S]*?</nav>`),
		regexp.MustCompile(`(?is)<select\b[^>]*>[\s\S]*?</select>`),
		regexp.MustCompile(`(?is)<textarea\b[^>]*>[\s\S]*?</textarea>`),
	}
	reHTMLTag = regexp.MustCompile(`<[^>]+>`)
	reMultiBlank       = regexp.MustCompile(`\n{3,}`)
	reSpaceRun         = regexp.MustCompile(`[ \t]+`)
	reTrailingCount    = regexp.MustCompile(`\s*[\(\[（【]\s*\d+\s*[\)\]）】]\s*$`)
	rePureIndexAnchor  = regexp.MustCompile(`^[qQ#第]?\d+[.、题页个条项]?$`)
)

var nonKnowledgeAnchors = map[string]bool{
	"上一题": true, "下一题": true, "上一页": true, "下一页": true, "第一题": true, "最后一题": true,
	"隐藏答案": true, "显示答案": true, "查看答案": true, "收起答案": true, "查看解析": true, "隐藏解析": true,
	"加入复习": true, "移出复习": true, "取消复习": true, "需复习": true, "待复习": true, "已复习": true,
	"加入错题": true, "加入错题本": true, "移出错题": true, "已掌握": true, "未掌握": true, "已做": true, "未做": true,
	"标记": true, "已标记": true, "收藏": true, "取消收藏": true, "已收藏": true, "错题": true, "错题本": true,
	"答题卡": true, "背题模式": true, "刷题模式": true, "顺序练习": true, "随机练习": true, "随机抽题": true,
	"提交答案": true, "交卷": true, "重新开始": true, "重置进度": true, "清空记录": true,
	"筛选": true, "全部": true, "全部题目": true, "重置筛选": true, "全选": true, "反选": true, "取消全选": true,
	"确认": true, "取消": true, "确定": true, "关闭": true, "返回": true, "返回顶部": true,
	"展开": true, "收起": true, "更多": true, "设置": true, "搜索": true, "刷新": true,
	"复制": true, "粘贴": true, "导出": true, "导入": true, "保存": true, "编辑": true, "删除": true, "新增": true, "新建": true,
	"目录": true, "大纲": true, "文档名称": true, "文件名": true,
	"previous": true, "next": true, "filter": true, "review": true, "hide answer": true, "show answer": true,
	"add to review": true, "needs review": true, "submit": true, "reset": true, "close": true, "back": true,
}

/** isNonKnowledgeAnchor：过滤文档文件名、界面按钮、筛选标签、翻页控件等非正文知识点锚点 */
func isNonKnowledgeAnchor(docPath, anchor string) bool {
	s := collapseSpaces(anchor)
	s = strings.TrimSpace(reTrailingCount.ReplaceAllString(s, ""))
	s = strings.Trim(s, "「」『』[]()【】<>\"'`“”‘’：:。.!?？,，、·")
	s = collapseSpaces(s)
	if s == "" {
		return true
	}
	if rePureIndexAnchor.MatchString(s) {
		return true
	}
	low := strings.ToLower(s)
	if nonKnowledgeAnchors[low] {
		return true
	}
	base := strings.ToLower(strings.TrimSpace(path.Base(docPath)))
	if base != "" {
		stem := strings.TrimSuffix(base, strings.ToLower(path.Ext(base)))
		if low == base || (stem != "" && low == stem) {
			return true
		}
	}
	return false
}

/** annotationExtractSource：对 HTML 文档剥离脚本、标题、按钮与导航控件，仅提取实质正文供 AI 批注 */
func annotationExtractSource(docPath, rawSource string) string {
	switch strings.ToLower(path.Ext(docPath)) {
	case ".html", ".htm", ".xhtml", ".shtml":
		s := reHTMLComment.ReplaceAllString(rawSource, "\n")
		for _, re := range reHTMLChromeBlocks {
			s = re.ReplaceAllString(s, "\n")
		}
		s = reHTMLTag.ReplaceAllString(s, " ")
		s = html.UnescapeString(s)
		s = reSpaceRun.ReplaceAllString(s, " ")
		s = reMultiBlank.ReplaceAllString(s, "\n\n")
		cleaned := strings.TrimSpace(s)
		if cleaned != "" {
			return cleaned
		}
	}
	return rawSource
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
	items = stripNoiseAnnotations(p, items)
	items = s.enrichPDFAnnotations(ws, p, hash, items)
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
	annoVisibleMaxWindows  = 5
	annoChunkRunes         = 6000
	annoSnippetMaxRunes    = 12000
	annoSnippetRetryRunes  = 4000
)

type extractedAnno struct {
	Anchor        string
	Question      string
	ContextBefore string
	ContextAfter  string
}

/** collapseSpaces：合并连续空白，用于锚点匹配与去重 */
func collapseSpaces(v string) string {
	return strings.Join(strings.Fields(strings.TrimSpace(v)), " ")
}

/** splitVisibleWindows：将当前可见区域切分并收敛为不超过 maxWindows（默认 5）个窗口 */
func splitVisibleWindows(visibleText string, windows []string, maxWindows, maxPerWindow int) []string {
	if maxWindows <= 0 {
		maxWindows = annoVisibleMaxWindows
	}
	if maxPerWindow <= 0 {
		maxPerWindow = annoChunkRunes
	}
	cleaned := make([]string, 0, len(windows))
	for _, w := range windows {
		t := strings.TrimSpace(w)
		if t != "" {
			cleaned = append(cleaned, t)
		}
	}
	if len(cleaned) == 0 && strings.TrimSpace(visibleText) != "" {
		// 先按较小片段拆分，再合并成最多 5 个窗口，便于最多 5 并发批注
		partMax := maxPerWindow
		raw := strings.TrimSpace(visibleText)
		if runes := utf8.RuneCountInString(raw); runes > 800 {
			est := (runes + maxWindows - 1) / maxWindows
			if est < 600 {
				est = 600
			}
			if est < partMax {
				partMax = est
			}
		}
		cleaned = splitAnnotationChunks(raw, partMax)
	}
	if len(cleaned) == 0 {
		return nil
	}
	// 如果窗口数超过 maxWindows，按相邻分组均匀合并为 <= maxWindows 个
	var out []string
	if len(cleaned) > maxWindows {
		out = make([]string, 0, maxWindows)
		for g := 0; g < maxWindows; g++ {
			start := g * len(cleaned) / maxWindows
			end := (g + 1) * len(cleaned) / maxWindows
			if end <= start {
				continue
			}
			joined := strings.TrimSpace(strings.Join(cleaned[start:end], "\n\n"))
			if joined != "" {
				out = append(out, joined)
			}
		}
	} else {
		out = cleaned
	}
	for i, w := range out {
		if utf8.RuneCountInString(w) > maxPerWindow {
			out[i] = clampRunes(w, maxPerWindow)
		}
	}
	return out
}

func extractLocalContextAround(chunk, anchor string) (before, after string) {
	if strings.TrimSpace(chunk) == "" || strings.TrimSpace(anchor) == "" {
		return "", ""
	}
	lowerChunk := strings.ToLower(chunk)
	lowerAnchor := strings.ToLower(strings.TrimSpace(anchor))
	idx := strings.Index(lowerChunk, lowerAnchor)
	if idx < 0 {
		words := strings.Fields(lowerAnchor)
		if len(words) > 0 {
			idx = strings.Index(lowerChunk, words[0])
		}
	}
	if idx < 0 {
		return clampRunes(chunk, 360), ""
	}
	preRunes := []rune(chunk[:idx])
	if len(preRunes) > 360 {
		preRunes = preRunes[len(preRunes)-360:]
	}
	restStart := idx + len(lowerAnchor)
	if restStart > len(chunk) {
		restStart = len(chunk)
	}
	postRunes := []rune(chunk[restStart:])
	if len(postRunes) > 360 {
		postRunes = postRunes[:360]
	}
	return strings.TrimSpace(string(preRunes)), strings.TrimSpace(string(postRunes))
}

/** annotationSourceSnippet：裁剪并提取锚点周边上下文，避免解答/追问因全文过长触发模型上下文超限 */
func annotationSourceSnippet(source, anchor, before, after string, maxRunes int) string {
	if maxRunes <= 0 {
		maxRunes = annoSnippetMaxRunes
	}
	src := strings.TrimSpace(source)
	a := strings.TrimSpace(anchor)
	b := strings.TrimSpace(before)
	af := strings.TrimSpace(after)
	if utf8.RuneCountInString(src) <= maxRunes && (a == "" || strings.Contains(strings.ToLower(src), strings.ToLower(a))) {
		return src
	}
	headings := documentHeadingsHint(src)
	var headerBuf strings.Builder
	if headings != "" && headings != "（无显式标题）" {
		headerBuf.WriteString("[目录参考] " + clampRunes(headings, 300) + "\n")
	}
	header := headerBuf.String()
	budget := maxRunes - utf8.RuneCountInString(header)
	if budget < 600 {
		budget = maxRunes
		header = ""
	}

	// 尝试在已读取文本中定位锚点，截取锚点前后窗口
	var body string
	if src != "" && a != "" {
		lowerSrc := strings.ToLower(src)
		lowerA := strings.ToLower(a)
		idx := strings.Index(lowerSrc, lowerA)
		if idx < 0 {
			for _, tok := range strings.Fields(lowerA) {
				if utf8.RuneCountInString(tok) >= 2 {
					if p := strings.Index(lowerSrc, tok); p >= 0 {
						idx = p
						break
					}
				}
			}
		}
		if idx >= 0 {
			pre := []rune(src[:idx])
			post := []rune(src[idx:])
			half := budget / 2
			startOffset := 0
			if len(pre) > half {
				startOffset = len(pre) - half
			}
			preSlice := pre[startOffset:]
			remain := budget - len(preSlice)
			if len(post) > remain {
				post = post[:remain]
			}
			var sb strings.Builder
			if startOffset > 0 {
				sb.WriteString("...[前文省略]...\n")
			}
			sb.WriteString(string(preSlice))
			sb.WriteString(string(post))
			if len(src[idx:]) > len(string(post)) {
				sb.WriteString("\n...[后文省略]...")
			}
			body = sb.String()
		}
	}

	// 如果锚点位于 160 KB 截断范围外，优先使用保存/传入的局部上下文 + 文档开头摘要
	if body == "" {
		var localBuf strings.Builder
		if src != "" {
			headLen := budget / 4
			if headLen > 1200 {
				headLen = 1200
			}
			if headLen > 0 {
				localBuf.WriteString("[文档开头]\n" + clampRunes(src, headLen) + "\n\n")
			}
		}
		if b != "" || a != "" || af != "" {
			localBuf.WriteString("[当前片段上下文]\n")
			if b != "" {
				localBuf.WriteString(b + "\n")
			}
			if a != "" {
				localBuf.WriteString(a + "\n")
			}
			if af != "" {
				localBuf.WriteString(af + "\n")
			}
		}
		body = localBuf.String()
	}

	combined := strings.TrimSpace(header + body)
	if combined == "" {
		return clampRunes(src, maxRunes)
	}
	return clampRunes(combined, maxRunes)
}

func isContextLimitError(err error) bool {
	if err == nil {
		return false
	}
	msg := strings.ToLower(err.Error())
	var apiErr *apiError
	if errors.As(err, &apiErr) {
		msg += " " + strings.ToLower(apiErr.Message)
		if apiErr.Status == http.StatusRequestEntityTooLarge {
			return true
		}
	}
	for _, kw := range []string{"context", "token", "too long", "maximum", "length", "上下文", "过长", "exceed"} {
		if strings.Contains(msg, kw) {
			return true
		}
	}
	return false
}

func askAnnotationModelWithSnippet(
	ctx context.Context,
	endpoint *url.URL,
	cfg config.DocumentAI,
	docName, fullSource, anchor, before, after, prompt, sysPrompt string,
) (store.DocumentTurn, error) {
	snippet := annotationSourceSnippet(fullSource, anchor, before, after, annoSnippetMaxRunes)
	turn, err := askDocumentModelWithPrompt(ctx, endpoint, cfg, docName, snippet, nil, prompt, sysPrompt, nil)
	if err != nil && isContextLimitError(err) && utf8.RuneCountInString(snippet) > annoSnippetRetryRunes {
		smaller := annotationSourceSnippet(fullSource, anchor, before, after, annoSnippetRetryRunes)
		return askDocumentModelWithPrompt(ctx, endpoint, cfg, docName, smaller, nil, prompt, sysPrompt, nil)
	}
	return turn, err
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
func extractAnnotationsFromChunk(ctx context.Context, endpoint *url.URL, cfg config.DocumentAI, docName, headingsHint, chunk string, idx, total, minC, maxC int, modeName, modePrompt string, skipAnchors ...string) ([]extractedAnno, error) {
	skipHint := ""
	if len(skipAnchors) > 0 {
		var filtered []string
		normChunk := strings.ToLower(collapseSpaces(chunk))
		for _, a := range skipAnchors {
			t := strings.TrimSpace(a)
			if t != "" && strings.Contains(normChunk, strings.ToLower(collapseSpaces(t))) {
				filtered = append(filtered, t)
				if len(filtered) >= 24 {
					break
				}
			}
		}
		if len(filtered) > 0 {
			skipHint = "\n已存在批注的词条（请直接跳过，优先提取本段中尚未增强的新专有名词与关键概念）：" + strings.Join(filtered, "、")
		}
	}
	prompt := fmt.Sprintf(`请执行「AI 增强阅读」全文“你可能想问”词条挖掘（分段并行生成）。
文档名称：%s
文档基础信息：共 %d 段，当前只处理第 %d 段；当前段内容在下方“当前段”上下文中，请只针对当前段提取，不要臆造其他段落的词条。
文档标题参考：%s
当前模式：【%s】
侧重要求：%s%s

本段数量目标：从当前段中充分提取 %d 到 %d 个关键批注位置（遇到密集技术文档务必尽可能覆盖其中陌生的专有名词、缩写、寄存器、协议、API、命令、核心术语，不要漏掉重点词条）。
严格遵守以下锚点规范：
1. anchor 必须是当前段中【精确逐字出现】的词或极短术语（建议 2~24 个字符，如 "W25Q64"、"MISO"、"Page Program"、"GPIO_Init"），严禁照搬整句、严禁对章节标题写大段总结！
2. 只提取实质性的正文知识内容（如教程概念、题干考点、解析与答案中的专业知识点）；严禁批注文档名称/文件名、网页标题、以及界面按钮/状态标签/筛选与翻页控件（如“上一题”“下一题”“隐藏答案”“加入复习”“需复习”“筛选”“确认”“返回”等交互文字）。
3. 代码块（如函数名、宏定义、寄存器名、命令行参数）、表格、列表、题干与解析里的专有名词均可提取。
4. question 要直击本质，围绕该名词提出 1 到 3 个连贯问题：优先问“是什么？”，再搭配“怎么样？为什么？怎么做？在本实验或本文里有什么用？”等补充问法；允许包含多个问号（例如“USB TTL 是什么？在本实验里有什么用？”），写成一段简短提问（总字数不超过 80 字），同一个名词的多个问法放在同一个 question 里，不要拆成多个词条。

严格只输出 JSON 数组，不要输出任何额外说明或 Markdown 包装：
[{"anchor":"当前段中精确专有名词","question":"可含 1～3 个连贯问题（优先是什么，可接为什么/怎么做/有什么用），不超过80字"}]`, docName, total, idx+1, headingsHint, modeName, modePrompt, skipHint, minC, maxC)
	turn, err := askDocumentModelWithPrompt(ctx, endpoint, cfg, docName, chunk, nil, prompt, "你是一个精准高密度的文档增强阅读助手。只针对实质性知识正文批注，绝不提取文件名或页面按钮/标签控件。只输出合法 JSON 数组。", nil)
	if err != nil {
		return nil, err
	}
	items := parseExtractedAnnotations(turn.Answer)
	// 只保留确实出现在当前段内且属于实质知识内容的锚点，剔除文件名与界面控件词
	normChunk := strings.ToLower(collapseSpaces(chunk))
	kept := items[:0]
	for _, it := range items {
		a := collapseSpaces(it.Anchor)
		if a == "" || isNonKnowledgeAnchor(docName, a) {
			continue
		}
		if !strings.Contains(normChunk, strings.ToLower(a)) {
			continue
		}
		cb, ca := extractLocalContextAround(chunk, a)
		kept = append(kept, extractedAnno{
			Anchor:        clampRunes(a, 80),
			Question:      clampRunes(it.Question, 100),
			ContextBefore: cb,
			ContextAfter:  ca,
		})
	}
	if len(kept) > maxC {
		kept = kept[:maxC]
	}
	return kept, nil
}

/** extractAnnotationsFromWindows：按最多 5 个可见窗口并发提取批注，轮转合并与去重 */
func extractAnnotationsFromWindows(ctx context.Context, endpoint *url.URL, cfg config.DocumentAI, docName, headings string, windows []string, modeName, modePrompt string, minN, maxN int, skipAnchors ...string) ([]extractedAnno, error) {
	if len(windows) == 0 {
		return nil, nil
	}
	if len(windows) > annoVisibleMaxWindows {
		windows = splitVisibleWindows("", windows, annoVisibleMaxWindows, annoChunkRunes)
	}
	n := len(windows)
	results := make([][]extractedAnno, n)
	errs := make([]error, n)
	sem := make(chan struct{}, annoExtractConcurrency)
	var wg sync.WaitGroup
	for i := range windows {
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
			items, err := extractAnnotationsFromChunk(ctx, endpoint, cfg, docName, headings, windows[i], i, n, minC, maxC, modeName, modePrompt, skipAnchors...)
			if err != nil {
				errs[i] = err
				return
			}
			results[i] = items
		}()
	}
	wg.Wait()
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
	if (success == 0 || len(merged) == 0) && firstErr != nil {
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
	if (success == 0 || len(merged) == 0) && firstErr != nil {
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
		Force       bool     `json:"force"`
		Density     string   `json:"density"`
		ModeID      string   `json:"modeId"`
		ModeName    string   `json:"modeName"`
		ModePrompt  string   `json:"modePrompt"`
		Mode        string   `json:"mode"`
		VisibleText string   `json:"visibleText"`
		Windows     []string `json:"windows"`
		Page        int      `json:"page"`
		Pages       []int    `json:"pages"`
	}
	if raw, err := io.ReadAll(io.LimitReader(r.Body, 256<<10)); err == nil && len(strings.TrimSpace(string(raw))) > 0 {
		_ = json.Unmarshal(raw, &in)
	}
	isVisible := strings.EqualFold(strings.TrimSpace(in.Mode), "visible")
	var visWindows []string
	if isVisible {
		if strings.EqualFold(path.Ext(p), ".pdf") && (len(in.Pages) > 0 || in.Page > 0) && len(in.Windows) == 0 && strings.TrimSpace(in.VisibleText) == "" {
			center := in.Page
			if center <= 0 && len(in.Pages) > 0 {
				center = in.Pages[0]
			}
			visWindows, _, _ = readDocumentPageWindows(ws, p, center, 2, in.Pages...)
		} else {
			visWindows = splitVisibleWindows(in.VisibleText, in.Windows, annoVisibleMaxWindows, annoChunkRunes)
		}
		if len(visWindows) == 0 {
			writeErr(w, r, errf(422, "invalid_visible_range", "当前可见范围内没有可提取的文本"))
			return
		}
	}
	source, err := readDocumentSource(ws, p)
	if err != nil {
		if isVisible && len(visWindows) > 0 {
			source = strings.Join(visWindows, "\n\n")
		} else {
			writeErr(w, r, err)
			return
		}
	}
	hash := docContentHash(source)
	ctx := r.Context()
	if !isVisible {
		if in.Force {
			_ = s.Store.DeleteDocumentAnnotationsByKind(ctx, ws.ID, p, hash, "doc", "visible", "meta")
		} else {
			rows, err := s.Store.DocumentAnnotations(ctx, ws.ID, p, hash)
			if err != nil {
				writeErr(w, r, err)
				return
			}
			if items, scanned, chatID := filterVisibleAnnotations(rows); scanned {
				items = stripNoiseAnnotations(p, items)
				items = s.enrichPDFAnnotations(ws, p, hash, items)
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
	}
	cfg, endpoint, err := s.docAIReady()
	if err != nil {
		writeErr(w, r, err)
		return
	}
	_, minN, maxN, modeName, modePrompt := resolveAnnotationSettings(cfg, in.Density, in.ModeID, in.ModeName, in.ModePrompt)

	if isVisible {
		visKey := docContentHash(strings.Join(visWindows, "\n"))
		flightKey := ws.ID + "\x00" + p + "\x00" + hash + "\x00visible\x00" + visKey
		err = s.annoFlightStore().run(flightKey, func() error {
			bgCtx, cancel := context.WithTimeout(context.Background(), 110*time.Second)
			defer cancel()
			bg := context.Background()
			preExisting, _ := s.Store.DocumentAnnotations(bg, ws.ID, p, hash)
			skipList := make([]string, 0, len(preExisting))
			for _, ex := range preExisting {
				if t := strings.TrimSpace(ex.AnchorText); t != "" {
					skipList = append(skipList, t)
				}
			}
			extractSrc := annotationExtractSource(p, source)
		extracted, err := extractAnnotationsFromWindows(bgCtx, endpoint, cfg, path.Base(p), documentHeadingsHint(extractSrc), visWindows, modeName, modePrompt, minN, maxN, skipList...)
			if err != nil {
				return err
			}
			existingRows, _ := s.Store.DocumentAnnotations(bg, ws.ID, p, hash)
			seenAnchors := map[string]bool{}
			for _, ex := range existingRows {
				if k := strings.ToLower(collapseSpaces(ex.AnchorText)); k != "" {
					seenAnchors[k] = true
				}
			}
			for _, item := range extracted {
				anchor := clampRunes(item.Anchor, 80)
				question := clampRunes(item.Question, 100)
				normKey := strings.ToLower(collapseSpaces(anchor))
				if anchor == "" || question == "" || normKey == "" || seenAnchors[normKey] {
					continue
				}
				seenAnchors[normKey] = true
				scopeKey := "vis:" + docContentHash(anchor+"|"+question)
				_, _ = s.Store.SaveDocumentAnnotation(bg, store.DocumentAnnotation{
					ID:            security.NewID(),
					WorkspaceID:   ws.ID,
					Path:          p,
					ContentHash:   hash,
					ScopeKey:      scopeKey,
					Kind:          "visible",
					AnchorText:    anchor,
					ContextBefore: clampRunes(item.ContextBefore, 400),
					ContextAfter:  clampRunes(item.ContextAfter, 400),
					Question:      question,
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
		items = stripNoiseAnnotations(p, items)
		items = s.enrichPDFAnnotations(ws, p, hash, items)
		s.notifyDocumentAnnotations(ws.ID, p)
		writeJSON(w, http.StatusOK, map[string]any{
			"contentHash":  hash,
			"scanned":      scanned,
			"cached":       false,
			"mode":         "visible",
			"windowsCount": len(visWindows),
			"chatId":       chatID,
			"items":        items,
		})
		return
	}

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
		extractSrc := annotationExtractSource(p, source)
		extracted, err := extractAnnotationsChunked(bgCtx, endpoint, cfg, path.Base(p), extractSrc, modeName, modePrompt, minN, maxN)
		if err != nil {
			return err
		}
		bg := context.Background()
		saved := 0
		for _, item := range extracted {
			anchor := clampRunes(item.Anchor, 80)
			question := clampRunes(item.Question, 100)
			if anchor == "" || question == "" {
				continue
			}
			scopeKey := "doc:" + docContentHash(anchor+"|"+question)
			if _, serr := s.Store.SaveDocumentAnnotation(bg, store.DocumentAnnotation{
				ID:            security.NewID(),
				WorkspaceID:   ws.ID,
				Path:          p,
				ContentHash:   hash,
				ScopeKey:      scopeKey,
				Kind:          "doc",
				AnchorText:    anchor,
				ContextBefore: clampRunes(item.ContextBefore, 400),
				ContextAfter:  clampRunes(item.ContextAfter, 400),
				Question:      question,
			}); serr == nil {
				saved++
			}
		}
		if saved > 0 {
			_, _ = s.Store.SaveDocumentAnnotation(bg, store.DocumentAnnotation{
				ID:          security.NewID(),
				WorkspaceID: ws.ID,
				Path:        p,
				ContentHash: hash,
				ScopeKey:    annoScannedScope,
				Kind:        "meta",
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
	items = stripNoiseAnnotations(p, items)
	items = s.enrichPDFAnnotations(ws, p, hash, items)
	s.notifyDocumentAnnotations(ws.ID, p)
	writeJSON(w, http.StatusOK, map[string]any{
		"contentHash": hash,
		"scanned":     scanned,
		"cached":      false,
		"chatId":      chatID,
		"items":       items,
	})
}

/** annoMarkdownListGuide：统一规范增强阅读回答以无序列表+加粗关键词分条输出，允许按小节标题分多组展示 */
const annoMarkdownListGuide = "排版与格式强制要求（用于 Markdown 渲染展示，严禁输出大段连续文字）：" +
	"尽可能使用 Markdown 无序列表「- **关键词**：内容」分条作答；不限制在单个列表内，内容涉及多个方面时，鼓励用「##### **小节标题**」分成多组无序列表" +
	"（例如：\n##### **核心机制**\n- **统一加偏移**：...\n- **实际效果**：...\n\n##### **易错点**\n- 注意事项...\n），" +
	"每条简明扼要、方便快速扫读。"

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
		writeJSON(w, http.StatusOK, s.enrichPDFAnnotation(ws, p, item))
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
			"\n\n请按增强阅读模式【" + modeName + "】（" + modePrompt + "）直击要点给出解答（总字数控制在360字以内），讲清它是什么、原理或在此文档中的作用，不要空泛套话；\n" +
			annoMarkdownListGuide +
			"\n再给出 2 个可继续追问的问题标题（仅标题，不要提前回答）。" +
			"\n严格只输出 JSON（answer 内用 \\n 换行区分 Markdown 小节标题与无序列表）：{\"answer\":\"##### **核心理解**\\n\\n- **核心含义**：...\\n- **文档作用**：...\\n\\n##### **易错点**\\n\\n- ...\",\"followUps\":[\"可能追问1\",\"可能追问2\"]}"
		bgCtx, cancel := context.WithTimeout(context.Background(), 90*time.Second)
		defer cancel()
		turn, err := askAnnotationModelWithSnippet(bgCtx, endpoint, cfg, path.Base(p), source, item.AnchorText, item.ContextBefore, item.ContextAfter, prompt, "你是一个精准凝练的文档增强阅读助手。answer 必须尽可能使用无序列表「- **关键词**：内容」分条作答，禁止大段纯文本，只输出合法 JSON。")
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
	writeJSON(w, http.StatusOK, s.enrichPDFAnnotation(ws, p, item))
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
		writeJSON(w, http.StatusOK, s.enrichPDFAnnotation(ws, p, existing))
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
		prompt := ctxBuf.String() + "\n请结合上下文，按增强阅读模式【" + modeName + "】（" + modePrompt + "）对「重点片段」中的关键专有名词或难点进行快速解读：\n" +
			"1. 围绕核心名词提炼 1 到 3 个连贯问题（优先“是什么？”，可搭配“怎么样？为什么？怎么做？在这里有什么用？”，允许包含多个问号，总字数不超过80字）；\n" +
			"2. 给出结构化解读答案（总字数控制在360字以内）。" + annoMarkdownListGuide + "\n" +
			"3. 再给出 2 个可能追问的问题标题（仅标题）。\n" +
			"严格只输出 JSON（answer 内用 \\n 换行区分 Markdown 小节标题与无序列表）：{\"question\":\"问题\",\"answer\":\"##### **核心理解**\\n\\n- **核心定义**：...\\n- **文档作用**：...\",\"followUps\":[\"追问1\",\"追问2\"]}"
		bgCtx, cancel := context.WithTimeout(context.Background(), 90*time.Second)
		defer cancel()
		turn, err := askAnnotationModelWithSnippet(bgCtx, endpoint, cfg, path.Base(p), source, anchor, before, after, prompt, "你是一个精准凝练的文档增强阅读助手。answer 必须尽可能使用无序列表「- **关键词**：内容」分条作答，禁止大段纯文本，只输出合法 JSON。")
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
	writeJSON(w, http.StatusOK, s.enrichPDFAnnotation(ws, p, result))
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
		writeJSON(w, http.StatusOK, s.enrichPDFAnnotation(ws, p, item))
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
			"\n\n用户继续追问：" + fuQ + "\n请直接用 Markdown 列表回答这个追问（总字数控制在360字以内）。\n" + annoMarkdownListGuide
		bgCtx, cancel := context.WithTimeout(context.Background(), 90*time.Second)
		defer cancel()
		turn, err := askAnnotationModelWithSnippet(bgCtx, endpoint, cfg, path.Base(p), source, item.AnchorText, item.ContextBefore, item.ContextAfter, prompt, "你是一个精准凝练的文档学习助手。回答必须尽可能使用无序列表「- **关键词**：内容」分条呈现，禁止大段纯文本。")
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
	writeJSON(w, http.StatusOK, s.enrichPDFAnnotation(ws, p, item))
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
	items = stripNoiseAnnotations(p, items)
	items = s.enrichPDFAnnotations(ws, p, hash, items)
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
