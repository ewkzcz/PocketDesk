/**
 * 电脑上已有的 Agent 会话：用于 /resume 指令，从 Claude Code、Codex、Pi、DSH、Antigravity 的本地会话记录中挑选当前目录的会话。
 */
package agent

import (
	"bufio"
	"bytes"
	"database/sql"
	"encoding/json"
	"io/fs"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"sort"
	"strings"
	"time"

	"github.com/ewkzcz/pocketdesk/server/internal/confdir"
	_ "modernc.org/sqlite"
)

/** History：一条可续聊的会话 */
type History struct {
	ID        string `json:"id"`
	Title     string `json:"title"`
	UpdatedAt int64  `json:"updatedAt"`
}

/** nonAlnum：Claude 项目目录名编码规则：非字母数字替换为 - */
var nonAlnum = regexp.MustCompile(`[^A-Za-z0-9]`)

/**
 * ListHistory：列出某目录下的历史会话，最多 limit 条，按更新时间倒序
 */
func ListHistory(kind, home, cwd string, limit int) []History {
	var out []History
	switch kind {
	case KindClaude:
		out = claudeHistory(home, cwd)
	case KindCodex:
		out = codexHistory(home, cwd)
	case KindPi:
		out = piHistory(home, cwd)
	case KindDSH:
		out = dshHistory(home, cwd)
	case KindAGY:
		out = agyHistory(home, cwd)
	}
	sort.Slice(out, func(i, j int) bool { return out[i].UpdatedAt > out[j].UpdatedAt })
	if limit > 0 && len(out) > limit {
		out = out[:limit]
	}
	if out == nil {
		out = []History{}
	}
	return out
}

/**
 * claudeHistory：配置目录（默认 ~/.claude）下的 projects/<编码后的目录>/<会话ID>.jsonl
 *
 * 处理流程：
 * 1、按目录编码规则找到项目目录
 * 2、每个 jsonl 取第一条用户消息作为标题
 */
func claudeHistory(home, cwd string) []History {
	// 1、项目目录
	dir := filepath.Join(confdir.Claude(home), "projects", nonAlnum.ReplaceAllString(cwd, "-"))
	entries, err := os.ReadDir(dir)
	if err != nil {
		return nil
	}
	var out []History
	// 2、逐个读取
	for _, e := range entries {
		if e.IsDir() || !strings.HasSuffix(e.Name(), ".jsonl") {
			continue
		}
		info, err := e.Info()
		if err != nil {
			continue
		}
		title := firstUserText(filepath.Join(dir, e.Name()), func(m map[string]any) string {
			if m["type"] == "summary" {
				s, _ := m["summary"].(string)
				return s
			}
			if m["type"] != "user" {
				return ""
			}
			msg, _ := m["message"].(map[string]any)
			return contentString(msg["content"])
		})
		out = append(out, History{ID: strings.TrimSuffix(e.Name(), ".jsonl"), Title: title, UpdatedAt: info.ModTime().UnixMilli()})
	}
	return out
}

/**
 * codexHistory：遍历数据目录（默认 ~/.codex）的 sessions 下各日期目录的 rollout 记录，按 session_meta 中的 cwd 过滤
 */
func codexHistory(home, cwd string) []History {
	root := filepath.Join(confdir.Codex(home), "sessions")
	var out []History
	filepath.WalkDir(root, func(p string, d fs.DirEntry, err error) error {
		if err != nil || d.IsDir() || !strings.HasPrefix(d.Name(), "rollout-") || !strings.HasSuffix(d.Name(), ".jsonl") {
			return nil
		}
		id, fcwd, title := codexMeta(p)
		if id == "" || filepath.Clean(fcwd) != filepath.Clean(cwd) {
			return nil
		}
		info, _ := d.Info()
		out = append(out, History{ID: id, Title: title, UpdatedAt: info.ModTime().UnixMilli()})
		return nil
	})
	return out
}

/** codexMeta：读取会话 ID、目录与第一条用户消息 */
func codexMeta(p string) (id, cwd, title string) {
	f, err := os.Open(p)
	if err != nil {
		return
	}
	defer f.Close()
	sc := bufio.NewScanner(f)
	sc.Buffer(make([]byte, 64*1024), 4<<20)
	for i := 0; sc.Scan() && i < 200; i++ {
		var m struct {
			Type    string         `json:"type"`
			Payload map[string]any `json:"payload"`
		}
		if json.Unmarshal(sc.Bytes(), &m) != nil {
			continue
		}
		switch m.Type {
		case "session_meta":
			id, _ = m.Payload["id"].(string)
			cwd, _ = m.Payload["cwd"].(string)
		case "response_item":
			if title == "" && m.Payload["type"] == "message" && m.Payload["role"] == "user" {
				t := contentString(m.Payload["content"])
				if !injected(t) {
					title = t
				}
			}
		}
		if id != "" && title != "" {
			break
		}
	}
	return id, cwd, snippet(title)
}

/** firstUserText：逐行读取，返回第一个非空标题 */
func firstUserText(p string, pick func(map[string]any) string) string {
	f, err := os.Open(p)
	if err != nil {
		return ""
	}
	defer f.Close()
	sc := bufio.NewScanner(f)
	sc.Buffer(make([]byte, 64*1024), 4<<20)
	for i := 0; sc.Scan() && i < 200; i++ {
		var m map[string]any
		if json.Unmarshal(sc.Bytes(), &m) != nil {
			continue
		}
		if t := strings.TrimSpace(pick(m)); t != "" && !injected(t) {
			return snippet(t)
		}
	}
	return ""
}

/** contentString：字符串或内容块数组中的文本 */
func contentString(v any) string {
	switch c := v.(type) {
	case string:
		return c
	case []any:
		for _, it := range c {
			if m, ok := it.(map[string]any); ok {
				if t, ok := m["text"].(string); ok && t != "" {
					return t
				}
			}
		}
	}
	return ""
}

/** snippet：单行化并截断到 40 字 */
func snippet(s string) string {
	s = strings.Join(strings.Fields(s), " ")
	if r := []rune(s); len(r) > 40 {
		return string(r[:40]) + "…"
	}
	return s
}

/** piSessionsDir：Pi 会话目录（~/.pi/agent/sessions 或 PI_CODING_AGENT_DIR/sessions） */
func piSessionsDir(home string) string {
	if d := confdir.Env("PI_CODING_AGENT_DIR"); d != "" {
		if h, err := os.UserHomeDir(); err == nil && filepath.Clean(h) == filepath.Clean(home) {
			return filepath.Join(d, "sessions")
		}
	}
	return filepath.Join(home, ".pi", "agent", "sessions")
}

/** piHistory：列出 Pi 在当前工作目录下的会话 */
func piHistory(home, cwd string) []History {
	root := piSessionsDir(home)
	var out []History
	filepath.WalkDir(root, func(p string, d fs.DirEntry, err error) error {
		if err != nil || d.IsDir() || !strings.HasSuffix(d.Name(), ".jsonl") {
			return nil
		}
		id, fcwd, title := piMeta(p)
		if id == "" || filepath.Clean(fcwd) != filepath.Clean(cwd) {
			return nil
		}
		info, _ := d.Info()
		out = append(out, History{ID: id, Title: title, UpdatedAt: info.ModTime().UnixMilli()})
		return nil
	})
	return out
}

/** piMeta：读取 Pi 会话文件头、目录与首条用户消息 */
func piMeta(p string) (id, cwd, title string) {
	f, err := os.Open(p)
	if err != nil {
		return
	}
	defer f.Close()
	sc := bufio.NewScanner(f)
	sc.Buffer(make([]byte, 64*1024), 4<<20)
	for i := 0; sc.Scan() && i < 200; i++ {
		var m struct {
			Type    string `json:"type"`
			ID      string `json:"id"`
			Cwd     string `json:"cwd"`
			Message struct {
				Role    string `json:"role"`
				Content any    `json:"content"`
			} `json:"message"`
		}
		if json.Unmarshal(sc.Bytes(), &m) != nil {
			continue
		}
		switch m.Type {
		case "session":
			id, cwd = m.ID, m.Cwd
		case "message":
			if title == "" && m.Message.Role == "user" {
				t := strings.TrimSpace(contentString(m.Message.Content))
				if t != "" && !injected(t) {
					title = t
				}
			}
		}
		if id != "" && title != "" {
			break
		}
	}
	return id, cwd, snippet(title)
}

/** dshSessionsDir：DSH 会话根目录 */
func dshSessionsDir(home string) string {
	return filepath.Join(home, ".dsh", "sessions")
}

/** readDshSessionData：读取 DSH session.v4.jsonl.zstd 或普通 jsonl */
func readDshSessionData(p string) ([]byte, error) {
	if !strings.HasSuffix(p, ".zstd") {
		return os.ReadFile(p)
	}
	zbin, err := exec.LookPath("zstd")
	if err != nil {
		return nil, err
	}
	cmd := exec.Command(zbin, "-dc", p)
	setHiddenAttr(cmd)
	return cmd.Output()
}

/** dshHistory：列出 DSH 在当前工作目录下的会话 */
func dshHistory(home, cwd string) []History {
	root := dshSessionsDir(home)
	var out []History
	filepath.WalkDir(root, func(p string, d fs.DirEntry, err error) error {
		if err != nil || d.IsDir() || (d.Name() != "session.v4.jsonl.zstd" && d.Name() != "session.jsonl") {
			return nil
		}
		id, fcwd, title := dshMeta(p)
		if id == "" || filepath.Clean(fcwd) != filepath.Clean(cwd) {
			return nil
		}
		info, _ := d.Info()
		out = append(out, History{ID: id, Title: title, UpdatedAt: info.ModTime().UnixMilli()})
		return nil
	})
	return out
}

/** dshMeta：解析 DSH 会话元数据、目录与标题 */
func dshMeta(p string) (id, cwd, title string) {
	b, err := readDshSessionData(p)
	if err != nil {
		return
	}
	sc := bufio.NewScanner(bytes.NewReader(b))
	sc.Buffer(make([]byte, 64*1024), 4<<20)
	var first, named string
	for i := 0; sc.Scan() && i < 200; i++ {
		var m struct {
			Type string          `json:"type"`
			ID   string          `json:"id"`
			Cwd  string          `json:"cwd"`
			Data json.RawMessage `json:"data"`
		}
		if json.Unmarshal(sc.Bytes(), &m) != nil {
			continue
		}
		switch m.Type {
		case "session":
			id, cwd = m.ID, m.Cwd
		case "session/title":
			var d struct {
				Title string `json:"title"`
			}
			if json.Unmarshal(m.Data, &d) == nil && strings.TrimSpace(d.Title) != "" {
				named = d.Title
			}
		case "user/message":
			if first == "" {
				var d struct {
					Content any `json:"content"`
					Source  struct {
						Kind string `json:"kind"`
					} `json:"source"`
				}
				if json.Unmarshal(m.Data, &d) == nil && d.Source.Kind == "user" {
					if t := strings.TrimSpace(contentString(d.Content)); t != "" && !injected(t) {
						first = t
					}
				}
			}
		}
	}
	return id, cwd, snippet(firstNonEmpty(named, first))
}

/** agyConversationsDB：Antigravity 会话索引库路径 */
func agyConversationsDB(home string) string {
	return filepath.Join(home, ".gemini", "antigravity-cli", "conversation_summaries.db")
}

/** agyConversationsDir：Antigravity 单会话库目录 */
func agyConversationsDir(home string) string {
	return filepath.Join(home, ".gemini", "antigravity-cli", "conversations")
}

type agySummary struct {
	ID        string
	Title     string
	Cwd       string
	UpdatedAt int64
}

/** agyListSummaries：读取 Antigravity conversation_summaries.db */
func agyListSummaries(home string, limit int) []agySummary {
	dbPath := agyConversationsDB(home)
	if _, err := os.Stat(dbPath); err != nil {
		return nil
	}
	db, err := sql.Open("sqlite", "file:"+dbPath+"?mode=ro&_busy_timeout=2000")
	if err != nil {
		return nil
	}
	defer db.Close()
	if limit <= 0 {
		limit = 200
	}
	rows, err := db.Query(`SELECT conversation_id, title, preview, workspace_uris, last_modified_time FROM conversation_summaries WHERE killed = 0 ORDER BY last_modified_time DESC LIMIT ?`, limit)
	if err != nil {
		return nil
	}
	defer rows.Close()
	var out []agySummary
	for rows.Next() {
		var id, title, preview, urisRaw, modRaw string
		if rows.Scan(&id, &title, &preview, &urisRaw, &modRaw) != nil || id == "" {
			continue
		}
		var uris []string
		_ = json.Unmarshal([]byte(urisRaw), &uris)
		cwd := ""
		for _, u := range uris {
			if p, err := url.Parse(u); err == nil && p.Scheme == "file" && p.Path != "" {
				cwd = p.Path
				break
			}
		}
		t := strings.TrimSpace(title)
		if t == "" {
			t = snippet(preview)
		}
		if t == "" {
			continue
		}
		out = append(out, agySummary{
			ID:        id,
			Title:     snippet(t),
			Cwd:       cwd,
			UpdatedAt: parseAGYTime(modRaw),
		})
	}
	return out
}

func parseAGYTime(s string) int64 {
	s = strings.TrimSpace(s)
	for _, layout := range []string{time.RFC3339Nano, "2006-01-02 15:04:05.999999999-07:00", "2006-01-02 15:04:05.999999999+00:00", "2006-01-02 15:04:05Z07:00", "2006-01-02 15:04:05"} {
		if t, err := time.Parse(layout, s); err == nil {
			return t.UnixMilli()
		}
	}
	return 0
}

/** agyHistory：列出 Antigravity 在当前工作目录下的会话 */
func agyHistory(home, cwd string) []History {
	clean := filepath.Clean(cwd)
	var out []History
	for _, item := range agyListSummaries(home, 200) {
		if item.Cwd != "" && filepath.Clean(item.Cwd) == clean {
			out = append(out, History{ID: item.ID, Title: item.Title, UpdatedAt: item.UpdatedAt})
		}
	}
	return out
}
