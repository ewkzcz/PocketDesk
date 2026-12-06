/**
 * 会话检查器：汇总环境（电脑名、工作区、Git 分支）、上下文占用分布、MCP 服务、记忆文件、Skills 与累计文件改动。
 */
package session

import (
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/ewkzcz/pocketdesk/server/internal/agent"
	"github.com/ewkzcz/pocketdesk/server/internal/store"
)

/** InspectorData：右侧/底部检查器面板所需完整快照 */
type InspectorData struct {
	Environment InspectorEnvironment `json:"environment"`
	Context     InspectorContext     `json:"context"`
	Changes     InspectorChanges     `json:"changes"`
}

type InspectorEnvironment struct {
	HostName      string `json:"hostName"`
	WorkspaceID   string `json:"workspaceId"`
	WorkspaceName string `json:"workspaceName"`
	WorkspaceRoot string `json:"workspaceRoot"`
	Cwd           string `json:"cwd"`
	AbsCwd        string `json:"absCwd"`
	GitRepo       bool   `json:"gitRepo"`
	Branch        string `json:"branch,omitempty"`
	Model         string `json:"model,omitempty"`
	Kind          string `json:"kind"`
	State         string `json:"state"`
	AutoApprove   bool   `json:"autoApprove"`
}

type InspectorContext struct {
	ContextWindow       int64                   `json:"contextWindow"`
	UsedTokens          int64                   `json:"usedTokens"`
	FreeTokens          int64                   `json:"freeTokens"`
	CompactBufferTokens int64                   `json:"compactBufferTokens"`
	Percent             int                     `json:"percent"`
	CanCompact          bool                    `json:"canCompact"`
	Turns               int                     `json:"turns"`
	CostUSD             float64                 `json:"costUsd,omitempty"`
	Breakdown           InspectorBreakdown      `json:"breakdown"`
	MCPServers          []InspectorMCPServer    `json:"mcpServers"`
	MemoryFiles         []InspectorMemoryFile   `json:"memoryFiles"`
	Skills              []string                `json:"skills"`
	MCPToolsTotal       int                     `json:"mcpToolsTotal"`
}

type InspectorBreakdown struct {
	Messages     int64 `json:"messages"`
	MCPTools     int64 `json:"mcpTools"`
	SystemTools  int64 `json:"systemTools"`
	SystemPrompt int64 `json:"systemPrompt"`
	Skills       int64 `json:"skills"`
	MemoryFiles  int64 `json:"memoryFiles"`
}

type InspectorMCPServer struct {
	Name       string `json:"name"`
	Source     string `json:"source"`
	ToolsCount int    `json:"toolsCount"`
}

type InspectorMemoryFile struct {
	Name   string `json:"name"`
	Path   string `json:"path"`
	Bytes  int64  `json:"bytes"`
	Tokens int64  `json:"tokens"`
}

type InspectorChanges struct {
	Count   int  `json:"count"`
	Added   int  `json:"added"`
	Removed int  `json:"removed"`
	Git     bool `json:"git"`
}

/** estimateTokens：按中英混排比例估算文本 token 数 */
func estimateTokens(s string) int64 {
	if s == "" {
		return 0
	}
	var cjk, ascii int64
	for _, r := range s {
		if r > 0x2E80 {
			cjk++
		} else {
			ascii++
		}
	}
	n := (cjk*3+1)/2 + (ascii+3)/4
	if n < 1 && utf8.RuneCountInString(s) > 0 {
		return 1
	}
	return n
}

func inferContextWindow(kind, model string) int64 {
	m := strings.ToLower(model)
	switch {
	case strings.Contains(m, "1m") || strings.Contains(m, "gemini"):
		return 1000000
	case kind == agent.KindAGY:
		return 1000000
	case kind == agent.KindDSH || strings.Contains(m, "deepseek"):
		return 128000
	case kind == agent.KindClaude:
		return 200000
	case kind == agent.KindCodex:
		return 200000
	default:
		return 200000
	}
}

/** Inspector：汇总会话的环境、上下文构成、工具扩展与文件改动统计 */
func (m *Manager) Inspector(ctx context.Context, id string) (InspectorData, error) {
	var out InspectorData
	s, err := m.d.Store.Session(ctx, id)
	if err != nil {
		return out, err
	}
	cfg := m.d.Config()
	ws, wsErr := m.d.Store.Workspace(ctx, s.WorkspaceID)
	cwd, cwdErr := m.absCwd(ctx, s)
	hostName := ""
	if hn, err := os.Hostname(); err == nil {
		hostName = strings.TrimSuffix(hn, ".local")
	}

	env := InspectorEnvironment{
		HostName:      hostName,
		WorkspaceID:   s.WorkspaceID,
		WorkspaceName: ws.Name,
		WorkspaceRoot: ws.RootPath,
		Cwd:           s.Cwd,
		AbsCwd:        cwd,
		Model:         s.Model,
		Kind:          s.Kind,
		State:         m.State(id),
		AutoApprove:   s.AutoApprove,
	}
	if s.Kind == "ai" || s.Kind == "assistant" {
		env.State = s.State
	}

	// 1、Git 仓库、分支与累计改动统计
	var files []FileChange
	var isGit bool
	if cwdErr == nil && cwd != "" {
		if rb, err := git(ctx, cwd, "rev-parse", "--show-toplevel"); err == nil {
			env.GitRepo = true
			isGit = true
			root := strings.TrimSpace(string(rb))
			if br, err := git(ctx, root, "rev-parse", "--abbrev-ref", "HEAD"); err == nil {
				env.Branch = strings.TrimSpace(string(br))
			}
			if env.Branch == "HEAD" || env.Branch == "" {
				if sha, err := git(ctx, root, "rev-parse", "--short", "HEAD"); err == nil {
					env.Branch = strings.TrimSpace(string(sha))
				}
			}
		}
		files, isGit = cumulative(ctx, cwd)
	}
	if !isGit {
		files = m.recorded(ctx, id)
	}
	var added, removed int
	for _, f := range files {
		added += f.Added
		removed += f.Removed
	}
	out.Changes = InspectorChanges{Count: len(files), Added: added, Removed: removed, Git: isGit}
	out.Environment = env

	// 2、上下文统计（来自事件记录、MCP、记忆文件与 Skills）
	home := ""
	if m.d.Home != nil {
		home = m.d.Home()
	}
	if home == "" {
		home, _ = os.UserHomeDir()
	}

	var msgTokens, lastInputTokens, lastOutputTokens int64
	var totalCost float64
	var turns int
	if evs, err := m.d.Store.EventsAfter(ctx, id, 0, 5000); err == nil {
		for _, e := range evs {
			var d map[string]any
			if json.Unmarshal(e.Data, &d) != nil {
				continue
			}
			switch e.Type {
			case "msg.user", "msg.done", "msg.host":
				txt, _ := d["text"].(string)
				msgTokens += estimateTokens(txt) + 6
			case "thinking":
				if d["done"] != true {
					txt, _ := d["text"].(string)
					msgTokens += estimateTokens(txt)
				}
			case "tool.start":
				sum, _ := d["summary"].(string)
				msgTokens += estimateTokens(sum) + 20
				if raw, err := json.Marshal(d["input"]); err == nil {
					msgTokens += estimateTokens(string(raw))
				}
			case "tool.end":
				txt, _ := d["output"].(string)
				msgTokens += estimateTokens(txt)
			case "usage":
				turns++
				if v, ok := d["inputTokens"].(float64); ok && v > 0 {
					lastInputTokens = int64(v)
				}
				if v, ok := d["outputTokens"].(float64); ok && v > 0 {
					lastOutputTokens = int64(v)
				}
				if v, ok := d["costUsd"].(float64); ok {
					totalCost += v
				}
			}
		}
	}

	// 记忆文件扫描（CLAUDE.md / AGENTS.md / GEMINI.md 等）
	memFiles, memTokens := scanMemoryFiles(cwd, ws.RootPath, home, wsErr == nil)
	mcpServers, mcpToolsTotal, mcpTokens := scanMCPServers(s, cwd, home, m.d.ToolsCmd != nil)

	var skills []string
	var skillsTokens int64
	if agent.Supported(s.Kind) && cwdErr == nil && cwd != "" {
		skCtx, cancel := context.WithTimeout(ctx, 2*time.Second)
		list, err := agent.ListSkills(skCtx, s.Kind, home, cwd, cfg.Agents[s.Kind])
		cancel()
		if err == nil {
			for _, sk := range list {
				if sk.Enabled {
					skills = append(skills, sk.Name)
					skillsTokens += 220
				}
			}
		}
	}
	if skills == nil {
		skills = []string{}
	}

	var sysToolsTokens, sysPromptTokens int64
	isAgentKind := s.Kind != KindTerminal && s.Kind != "assistant" && s.Kind != "ai"
	if isAgentKind {
		sysToolsTokens = 12000
		sysPromptTokens = 2600 + estimateTokens(s.Instruction)
	} else if s.Kind == "ai" {
		sysPromptTokens = 320 + estimateTokens(s.Instruction)
	}

	measuredTotal := lastInputTokens + lastOutputTokens
	overhead := mcpTokens + sysToolsTokens + sysPromptTokens + skillsTokens + memTokens
	if measuredTotal > overhead && measuredTotal-overhead > msgTokens {
		msgTokens = measuredTotal - overhead
	}

	win := inferContextWindow(s.Kind, s.Model)
	if s.Kind == "ai" && cfg.DocumentAI.Model != "" {
		win = inferContextWindow("ai", cfg.DocumentAI.Model)
	}
	var compactBuf int64
	if isAgentKind {
		compactBuf = win * 3 / 100
	}
	used := msgTokens + overhead
	if used > win {
		used = win
	}
	free := win - used - compactBuf
	if free < 0 {
		free = 0
	}
	pct := 0
	if win > 0 {
		pct = int((used * 100) / win)
		if used > 0 && pct == 0 {
			pct = 1
		}
		if pct > 100 {
			pct = 100
		}
	}

	out.Context = InspectorContext{
		ContextWindow:       win,
		UsedTokens:          used,
		FreeTokens:          free,
		CompactBufferTokens: compactBuf,
		Percent:             pct,
		CanCompact:          isAgentKind,
		Turns:               turns,
		CostUSD:             totalCost,
		Breakdown: InspectorBreakdown{
			Messages:     msgTokens,
			MCPTools:     mcpTokens,
			SystemTools:  sysToolsTokens,
			SystemPrompt: sysPromptTokens,
			Skills:       skillsTokens,
			MemoryFiles:  memTokens,
		},
		MCPServers:    mcpServers,
		MemoryFiles:   memFiles,
		Skills:        skills,
		MCPToolsTotal: mcpToolsTotal,
	}
	return out, nil
}

func scanMemoryFiles(cwd, wsRoot, home string, hasWs bool) ([]InspectorMemoryFile, int64) {
	seen := map[string]bool{}
	var candidates []string
	addDir := func(dir string) {
		if dir == "" {
			return
		}
		for _, name := range []string{"AGENTS.md", "CLAUDE.md", "CLAUDE.local.md", "GEMINI.md", ".cursorrules"} {
			candidates = append(candidates, filepath.Join(dir, name))
		}
	}
	addDir(cwd)
	if hasWs && wsRoot != "" && wsRoot != cwd {
		addDir(wsRoot)
	}
	if home != "" {
		candidates = append(candidates,
			filepath.Join(home, ".claude", "CLAUDE.md"),
			filepath.Join(home, ".codex", "AGENTS.md"),
			filepath.Join(home, ".gemini", "GEMINI.md"),
		)
	}
	var out []InspectorMemoryFile
	var total int64
	for _, p := range candidates {
		abs, err := filepath.Abs(p)
		if err != nil || seen[abs] {
			continue
		}
		seen[abs] = true
		info, err := os.Stat(abs)
		if err != nil || info.IsDir() || info.Size() == 0 || info.Size() > 512<<10 {
			continue
		}
		b, err := os.ReadFile(abs)
		if err != nil {
			continue
		}
		tok := estimateTokens(string(b))
		out = append(out, InspectorMemoryFile{
			Name:   filepath.Base(abs),
			Path:   abs,
			Bytes:  info.Size(),
			Tokens: tok,
		})
		total += tok
	}
	if out == nil {
		out = []InspectorMemoryFile{}
	}
	return out, total
}

func scanMCPServers(s store.Session, cwd, home string, hasBuiltIn bool) ([]InspectorMCPServer, int, int64) {
	out := []InspectorMCPServer{}
	seen := map[string]bool{}
	addServer := func(name, source string, tools int) {
		if name == "" || seen[name] {
			return
		}
		seen[name] = true
		out = append(out, InspectorMCPServer{Name: name, Source: source, ToolsCount: tools})
	}
	if hasBuiltIn && s.Kind != KindTerminal && s.Kind != "assistant" && s.Kind != "ai" {
		tools := 1
		if !s.AutoApprove && s.Kind == agent.KindClaude {
			tools = 2
		}
		addServer("pocketdesk", "内置", tools)
	}
	readJSONServers := func(path, source string) {
		if path == "" {
			return
		}
		b, err := os.ReadFile(path)
		if err != nil {
			return
		}
		var doc struct {
			MCPServers map[string]any `json:"mcpServers"`
			Projects   map[string]struct {
				MCPServers map[string]any `json:"mcpServers"`
			} `json:"projects"`
		}
		if json.Unmarshal(b, &doc) != nil {
			return
		}
		for k := range doc.MCPServers {
			addServer(k, source, 4)
		}
		if cwd != "" {
			if proj, ok := doc.Projects[cwd]; ok {
				for k := range proj.MCPServers {
					addServer(k, source, 4)
				}
			}
		}
	}
	if home != "" {
		readJSONServers(filepath.Join(home, ".claude.json"), "Claude")
		readJSONServers(filepath.Join(home, ".claude", "settings.json"), "Claude")
		readJSONServers(filepath.Join(home, ".gemini", "settings.json"), "Antigravity")
		readJSONServers(filepath.Join(home, ".gemini", "antigravity", "mcp_config.json"), "Antigravity")
		if ents, err := os.ReadDir(filepath.Join(home, ".gemini", "antigravity-cli", "mcp")); err == nil {
			for _, ent := range ents {
				if ent.IsDir() {
					addServer(ent.Name(), "Antigravity", 3)
				}
			}
		}
		if b, err := os.ReadFile(filepath.Join(home, ".codex", "config.toml")); err == nil {
			for _, line := range strings.Split(string(b), "\n") {
				t := strings.TrimSpace(line)
				if strings.HasPrefix(t, "[mcp_servers.") && strings.HasSuffix(t, "]") {
					name := strings.TrimSuffix(strings.TrimPrefix(t, "[mcp_servers."), "]")
					name = strings.Trim(name, `"'`)
					if i := strings.IndexByte(name, '.'); i > 0 {
						name = name[:i]
					}
					addServer(name, "Codex", 4)
				}
			}
		}
	}
	var toolsTotal int
	for _, srv := range out {
		toolsTotal += srv.ToolsCount
	}
	return out, toolsTotal, int64(toolsTotal) * 350
}
