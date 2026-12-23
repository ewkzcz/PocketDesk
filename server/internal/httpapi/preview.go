/**
 * 网页与前端项目预览：发现工作区内的 HTML/SVG/Mermaid/Vue/React 项目，
 * 托管静态资源、按需启停开发服务、并代理本机开发端口及外部网页（供嵌入式浏览器跨端渲染）。
 */
package httpapi

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"io/fs"
	"mime"
	"net"
	"net/http"
	"net/http/httputil"
	"net/url"
	"os"
	"os/exec"
	"path"
	"path/filepath"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/ewkzcz/pocketdesk/server/internal/agent"
	"github.com/ewkzcz/pocketdesk/server/internal/security"
	"github.com/ewkzcz/pocketdesk/server/internal/session"
	"github.com/ewkzcz/pocketdesk/server/internal/store"
	"github.com/ewkzcz/pocketdesk/server/internal/sysenv"
	"github.com/ewkzcz/pocketdesk/server/internal/workspace"
)

const (
	previewMobileUA  = "Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36"
	previewDesktopUA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
)

var (
	ansiEscapeRe = regexp.MustCompile(`\x1b\[[0-9;]*[A-Za-z]`)
	localURLRe   = regexp.MustCompile(`https?://(?:localhost|127\.0\.0\.1|0\.0\.0\.0|\[::1\]):(\d{2,5})(?:[^\s"'<>]*)`)
	headTagRe    = regexp.MustCompile(`(?is)<head(\s[^>]*)?>`)
	baseTagRe    = regexp.MustCompile(`(?is)<base\s+[^>]*>`)
)

type previewFileItem struct {
	WsID    string `json:"wsId"`
	RelPath string `json:"relPath"`
	Name    string `json:"name"`
	Kind    string `json:"kind"` // html | svg | mermaid
}

type previewProjectItem struct {
	WsID      string            `json:"wsId"`
	RelDir    string            `json:"relDir"`
	Name      string            `json:"name"`
	Framework string            `json:"framework"`
	Scripts   []string          `json:"scripts"`
	DefScript string            `json:"defaultScript"`
	DistPath  string            `json:"distPath,omitempty"`
	Active    *previewDevView   `json:"active,omitempty"`
	Deps      map[string]string `json:"-"`
}

type previewDevView struct {
	ID      string `json:"id"`
	Name    string `json:"name"`
	WsID    string `json:"wsId"`
	RelDir  string `json:"relDir"`
	Script  string `json:"script"`
	Port    int    `json:"port"`
	URL     string `json:"url"`
	Running bool   `json:"running"`
	LogTail string `json:"logTail"`
	Err     string `json:"error,omitempty"`
}

type managedDevServer struct {
	mu      sync.Mutex
	id      string
	name    string
	wsID    string
	relDir  string
	script  string
	cmd     *exec.Cmd
	port    int
	rawURL  string
	running bool
	errMsg  string
	logs    []string
	readyCh chan struct{}
	once    sync.Once
}

func (d *managedDevServer) view() previewDevView {
	d.mu.Lock()
	defer d.mu.Unlock()
	return previewDevView{
		ID:      d.id,
		Name:    d.name,
		WsID:    d.wsID,
		RelDir:  d.relDir,
		Script:  d.script,
		Port:    d.port,
		URL:     d.rawURL,
		Running: d.running,
		LogTail: strings.Join(d.logs, "\n"),
		Err:     d.errMsg,
	}
}

func (d *managedDevServer) appendLog(line string) {
	clean := ansiEscapeRe.ReplaceAllString(strings.TrimRight(line, "\r\n"), "")
	if clean == "" {
		return
	}
	d.mu.Lock()
	d.logs = append(d.logs, clean)
	if len(d.logs) > 80 {
		d.logs = d.logs[len(d.logs)-80:]
	}
	if d.port == 0 {
		if m := localURLRe.FindStringSubmatch(clean); len(m) == 2 {
			if p, err := strconv.Atoi(m[1]); err == nil && p >= 1024 && p <= 65535 {
				d.port = p
				d.rawURL = fmt.Sprintf("http://127.0.0.1:%d/", p)
				d.once.Do(func() { close(d.readyCh) })
			}
		}
	}
	d.mu.Unlock()
}

/** previewSite：以独立回环端口托管某个 HTML 所在目录，让 /assets 这类根路径依赖正常加载 */
type previewSite struct {
	id       string
	wsID     string
	relPath  string
	rootPath string
	entry    string
	url      string
	handler  http.Handler
	server   *http.Server
	listener net.Listener
	created  time.Time
}

type previewSiteView struct {
	ID      string `json:"id"`
	WsID    string `json:"wsId"`
	RelPath string `json:"relPath"`
	Entry   string `json:"entry"`
	URL     string `json:"url"`
}

func (p *previewSite) view() previewSiteView {
	return previewSiteView{ID: p.id, WsID: p.wsID, RelPath: p.relPath, Entry: p.entry, URL: p.url}
}

type previewManager struct {
	mu         sync.Mutex
	devs       map[string]*managedDevServer
	sites      map[string]*previewSite
	siteByRoot map[string]*previewSite
}

func (s *Server) prevMgr() *previewManager {
	s.prevOnce.Do(func() {
		s.previews = &previewManager{
			devs:       map[string]*managedDevServer{},
			sites:      map[string]*previewSite{},
			siteByRoot: map[string]*previewSite{},
		}
	})
	return s.previews
}

/** StopAllPreviews：服务退出时停掉所有预览开发服务与静态预览端口 */
func (s *Server) StopAllPreviews() {
	if s == nil || s.previews == nil {
		return
	}
	m := s.previews
	m.mu.Lock()
	list := make([]*managedDevServer, 0, len(m.devs))
	for _, d := range m.devs {
		list = append(list, d)
	}
	m.devs = map[string]*managedDevServer{}
	sites := make([]*previewSite, 0, len(m.sites))
	for _, p := range m.sites {
		sites = append(sites, p)
	}
	m.sites = map[string]*previewSite{}
	m.siteByRoot = map[string]*previewSite{}
	m.mu.Unlock()
	for _, d := range list {
		stopManagedDev(d)
	}
	for _, p := range sites {
		_ = p.server.Close()
	}
}

func stopManagedDev(d *managedDevServer) {
	d.mu.Lock()
	cmd := d.cmd
	running := d.running
	d.running = false
	d.mu.Unlock()
	if !running || cmd == nil || cmd.Process == nil {
		return
	}
	stopPreviewProcGroup(cmd)
	done := make(chan struct{})
	go func() {
		_, _ = cmd.Process.Wait()
		close(done)
	}()
	select {
	case <-done:
	case <-time.After(1500 * time.Millisecond):
		killPreviewProcGroup(cmd)
	}
}

/** previewDiscover：扫描工作区内的 HTML/SVG/Mermaid 文件与 Vue/React 前端工程 */
func (s *Server) previewDiscover(w http.ResponseWriter, r *http.Request) {
	q := r.URL.Query()
	var wsID, relCwd string
	if sid := q.Get("session"); sid != "" {
		sess, err := s.Store.Session(r.Context(), sid)
		if err != nil {
			writeErr(w, r, err)
			return
		}
		wsID, relCwd = sess.WorkspaceID, sess.Cwd
	} else {
		wsID, relCwd = q.Get("ws"), q.Get("cwd")
	}
	if wsID == "" {
		list, err := s.Store.Workspaces(r.Context())
		if err != nil {
			writeErr(w, r, err)
			return
		}
		defPath := filepath.Clean(s.Cfg.Get().DefaultWorkspace)
		for _, ws := range list {
			if ws.ID == store.ComputerID {
				continue
			}
			wsID = ws.ID
			if filepath.Clean(ws.RootPath) == defPath {
				break
			}
		}
	}
	var files []previewFileItem
	var projects []previewProjectItem
	if wsID != "" {
		ws, err := s.Store.Workspace(r.Context(), wsID)
		if err == nil {
			baseRel := filepath.ToSlash(filepath.Clean(relCwd))
			if baseRel == "" || baseRel == "." || baseRel == "/" {
				baseRel = "."
			}
			absBase, err := workspace.Resolve(ws.RootPath, baseRel)
			if err != nil {
				absBase = ws.RootPath
				baseRel = "."
			}
			files, projects = scanPreviewDir(ws, absBase)
		}
	}

	mgr := s.prevMgr()
	mgr.mu.Lock()
	running := make([]previewDevView, 0, len(mgr.devs))
	byKey := map[string]previewDevView{}
	for _, d := range mgr.devs {
		v := d.view()
		if v.Running {
			running = append(running, v)
			byKey[v.WsID+"\x00"+v.RelDir] = v
		}
	}
	mgr.mu.Unlock()
	for i := range projects {
		if v, ok := byKey[projects[i].WsID+"\x00"+projects[i].RelDir]; ok {
			vv := v
			projects[i].Active = &vv
		}
	}
	writeJSON(w, 200, map[string]any{
		"wsId":     wsID,
		"files":    files,
		"projects": projects,
		"running":  running,
	})
}

func scanPreviewDir(ws store.Workspace, scanRoot string) ([]previewFileItem, []previewProjectItem) {
	var files []previewFileItem
	var projects []previewProjectItem
	skipDirs := map[string]bool{
		"node_modules": true, ".git": true, ".next": true, ".nuxt": true,
		".vite": true, ".dart_tool": true, "target": true, "vendor": true,
		".idea": true, ".gradle": true, "Pods": true, "build": true, "dist": true,
	}
	cleanWs := filepath.Clean(ws.RootPath)
	if ev, err := filepath.EvalSymlinks(cleanWs); err == nil {
		cleanWs = ev
	}
	baseDepth := strings.Count(filepath.Clean(scanRoot), string(filepath.Separator))

	_ = filepath.WalkDir(scanRoot, func(p string, d fs.DirEntry, err error) error {
		if err != nil {
			return nil
		}
		name := d.Name()
		depth := strings.Count(filepath.Clean(p), string(filepath.Separator)) - baseDepth
		if d.IsDir() {
			if depth > 0 && (skipDirs[name] || strings.HasPrefix(name, ".") || depth > 3) {
				if (name == "dist" || name == "build") && depth <= 2 {
					idx := filepath.Join(p, "index.html")
					if st, serr := os.Stat(idx); serr == nil && !st.IsDir() {
						if rel, rerr := filepath.Rel(cleanWs, idx); rerr == nil {
							files = append(files, previewFileItem{WsID: ws.ID, RelPath: filepath.ToSlash(rel), Name: filepath.ToSlash(rel), Kind: "html"})
						}
					}
				}
				return fs.SkipDir
			}
			return nil
		}
		if len(files) >= 120 && len(projects) >= 40 {
			return fs.SkipAll
		}
		rel, rerr := filepath.Rel(cleanWs, p)
		if rerr != nil {
			return nil
		}
		slashRel := filepath.ToSlash(rel)
		low := strings.ToLower(name)
		switch {
		case strings.HasSuffix(low, ".html"), strings.HasSuffix(low, ".htm"):
			files = append(files, previewFileItem{WsID: ws.ID, RelPath: slashRel, Name: name, Kind: "html"})
		case low == "package.json":
			if proj, ok := parsePreviewProject(ws.ID, cleanWs, filepath.Dir(p), p); ok {
				projects = append(projects, proj)
			}
		}
		return nil
	})
	sort.Slice(files, func(i, j int) bool { return files[i].RelPath < files[j].RelPath })
	if files == nil {
		files = []previewFileItem{}
	}
	if projects == nil {
		projects = []previewProjectItem{}
	}
	return files, projects
}

func parsePreviewProject(wsID, wsRoot, projDir, pkgPath string) (previewProjectItem, bool) {
	b, err := os.ReadFile(pkgPath)
	if err != nil {
		return previewProjectItem{}, false
	}
	var pkg struct {
		Name            string            `json:"name"`
		Scripts         map[string]string `json:"scripts"`
		Dependencies    map[string]string `json:"dependencies"`
		DevDependencies map[string]string `json:"devDependencies"`
	}
	if json.Unmarshal(b, &pkg) != nil || len(pkg.Scripts) == 0 {
		return previewProjectItem{}, false
	}
	hasScript := func(k string) bool { _, ok := pkg.Scripts[k]; return ok }
	defScript := ""
	for _, cand := range []string{"dev", "start", "serve", "preview"} {
		if hasScript(cand) {
			defScript = cand
			break
		}
	}
	if defScript == "" {
		return previewProjectItem{}, false
	}
	relDir, err := filepath.Rel(wsRoot, projDir)
	if err != nil {
		return previewProjectItem{}, false
	}
	relSlash := filepath.ToSlash(relDir)
	if relSlash == "" {
		relSlash = "."
	}
	fw := detectFrontendFramework(pkg.Dependencies, pkg.DevDependencies)
	var scripts []string
	for k := range pkg.Scripts {
		if k == "dev" || k == "start" || k == "serve" || k == "preview" || k == "build" {
			scripts = append(scripts, k)
		}
	}
	sort.Strings(scripts)
	distPath := ""
	for _, dist := range []string{"dist/index.html", "build/index.html", ".output/public/index.html"} {
		if _, err := os.Stat(filepath.Join(projDir, filepath.FromSlash(dist))); err == nil {
			if relSlash == "." {
				distPath = dist
			} else {
				distPath = relSlash + "/" + dist
			}
			break
		}
	}
	name := strings.TrimSpace(pkg.Name)
	if name == "" {
		name = filepath.Base(projDir)
	}
	return previewProjectItem{
		WsID:      wsID,
		RelDir:    relSlash,
		Name:      name,
		Framework: fw,
		Scripts:   scripts,
		DefScript: defScript,
		DistPath:  distPath,
	}, true
}

func detectFrontendFramework(deps, devDeps map[string]string) string {
	has := func(k string) bool {
		_, a := deps[k]
		_, b := devDeps[k]
		return a || b
	}
	switch {
	case has("nuxt"):
		return "Nuxt"
	case has("next"):
		return "Next.js"
	case has("vue"):
		return "Vue"
	case has("react"):
		return "React"
	case has("svelte"):
		return "Svelte"
	case has("astro"):
		return "Astro"
	case has("@angular/core"):
		return "Angular"
	case has("vite"):
		return "Vite"
	default:
		return "Web"
	}
}

/** previewDevStart：启动工作区里的 Vue / React 等前端开发服务器 */
func (s *Server) previewDevStart(w http.ResponseWriter, r *http.Request) {
	var in struct {
		WorkspaceID string `json:"workspaceId"`
		Dir         string `json:"dir"`
		Script      string `json:"script"`
	}
	if err := readJSON(r, &in); err != nil {
		writeErr(w, r, err)
		return
	}
	ws, err := s.Store.Workspace(r.Context(), in.WorkspaceID)
	if err != nil {
		writeErr(w, r, err)
		return
	}
	relDir := filepath.ToSlash(filepath.Clean(in.Dir))
	if relDir == "" || relDir == "/" {
		relDir = "."
	}
	view, err := s.startPreviewDev(r.Context(), ws, relDir, in.Script)
	if err != nil {
		writeErr(w, r, err)
		return
	}
	s.audit(r, "preview.dev.start", map[string]string{"ws": ws.ID, "dir": relDir, "script": view.Script})
	writeJSON(w, 200, view)
}

/** startPreviewDev：启动或复用前端开发服务器，供手动打开与 Agent 自动预览共用 */
func (s *Server) startPreviewDev(ctx context.Context, ws store.Workspace, relDir, inScript string) (previewDevView, error) {
	if relDir == "" || relDir == "/" {
		relDir = "."
	}
	absDir, err := workspace.Resolve(ws.RootPath, relDir)
	if err != nil {
		return previewDevView{}, err
	}
	pkgBytes, err := os.ReadFile(filepath.Join(absDir, "package.json"))
	if err != nil {
		return previewDevView{}, errf(400, "no_package_json", "目录中未找到 package.json")
	}
	var pkg struct {
		Name    string            `json:"name"`
		Scripts map[string]string `json:"scripts"`
	}
	if json.Unmarshal(pkgBytes, &pkg) != nil {
		return previewDevView{}, errf(400, "bad_package_json", "package.json 格式不正确")
	}
	script := strings.TrimSpace(inScript)
	if script == "" {
		for _, cand := range []string{"dev", "start", "serve", "preview"} {
			if _, ok := pkg.Scripts[cand]; ok {
				script = cand
				break
			}
		}
	}
	if _, ok := pkg.Scripts[script]; !ok {
		return previewDevView{}, errf(400, "bad_script", "package.json 中没有对应的启动脚本")
	}

	mgr := s.prevMgr()
	mgr.mu.Lock()
	for _, existing := range mgr.devs {
		v := existing.view()
		if v.Running && v.WsID == ws.ID && v.RelDir == relDir && v.Script == script {
			mgr.mu.Unlock()
			return v, nil
		}
	}
	mgr.mu.Unlock()

	bin := detectPackageRunner(absDir)
	binPath, err := agent.LookPath(bin)
	if err != nil {
		return previewDevView{}, errf(400, "no_runner", "电脑上找不到 "+bin+" 命令")
	}
	args := []string{"run", script}
	if bin == "yarn" {
		args = []string{script}
	}
	cmd := exec.Command(binPath, args...)
	cmd.Dir = absDir
	cmd.Env = agent.WithToolPath(sysenv.Login(), nil)
	setPreviewProcGroup(cmd)
	pr, pw := io.Pipe()
	cmd.Stdout = pw
	cmd.Stderr = pw
	if err := cmd.Start(); err != nil {
		_ = pw.Close()
		_ = pr.Close()
		return previewDevView{}, err
	}
	_ = pw.Close()

	name := strings.TrimSpace(pkg.Name)
	if name == "" {
		name = filepath.Base(absDir)
	}
	d := &managedDevServer{
		id:      security.NewID(),
		name:    name,
		wsID:    ws.ID,
		relDir:  relDir,
		script:  script,
		cmd:     cmd,
		running: true,
		readyCh: make(chan struct{}),
	}
	mgr.mu.Lock()
	mgr.devs[d.id] = d
	mgr.mu.Unlock()

	go func() {
		sc := bufio.NewScanner(pr)
		sc.Buffer(make([]byte, 32*1024), 1<<20)
		for sc.Scan() {
			d.appendLog(sc.Text())
		}
		_ = pr.Close()
		werr := cmd.Wait()
		d.mu.Lock()
		d.running = false
		if werr != nil && d.errMsg == "" {
			d.errMsg = werr.Error()
		}
		d.once.Do(func() { close(d.readyCh) })
		d.mu.Unlock()
	}()

	select {
	case <-d.readyCh:
	case <-time.After(3500 * time.Millisecond):
	case <-ctx.Done():
	}
	return d.view(), nil
}

func detectPackageRunner(dir string) string {
	for _, pair := range [][2]string{
		{"pnpm-lock.yaml", "pnpm"},
		{"yarn.lock", "yarn"},
		{"bun.lockb", "bun"},
		{"bun.lock", "bun"},
	} {
		if _, err := os.Stat(filepath.Join(dir, pair[0])); err == nil {
			return pair[1]
		}
	}
	return "npm"
}

func (s *Server) previewDevStop(w http.ResponseWriter, r *http.Request) {
	var in struct {
		ID string `json:"id"`
	}
	if err := readJSON(r, &in); err != nil {
		writeErr(w, r, err)
		return
	}
	mgr := s.prevMgr()
	mgr.mu.Lock()
	d := mgr.devs[in.ID]
	mgr.mu.Unlock()
	if d == nil {
		writeErr(w, r, errf(404, "not_found", "开发服务不存在"))
		return
	}
	stopManagedDev(d)
	writeJSON(w, 200, d.view())
}

func (s *Server) previewDevStatus(w http.ResponseWriter, r *http.Request) {
	id := r.PathValue("id")
	mgr := s.prevMgr()
	mgr.mu.Lock()
	d := mgr.devs[id]
	mgr.mu.Unlock()
	if d == nil {
		writeErr(w, r, errf(404, "not_found", "开发服务不存在"))
		return
	}
	writeJSON(w, 200, d.view())
}

/** previewWorkspaceFile：按静态网站方式托管工作区文件（支持 Vue/React dist、多文件 HTML、相对 JS/CSS 引用、SVG） */
func (s *Server) previewWorkspaceFile(w http.ResponseWriter, r *http.Request) {
	ws, err := s.wsOf(r)
	if err != nil {
		writeErr(w, r, err)
		return
	}
	rel := r.PathValue("path")
	if rel == "" {
		rel = "."
	}
	abs, err := workspace.Resolve(ws.RootPath, rel)
	if err != nil {
		writeErr(w, r, err)
		return
	}
	info, err := os.Stat(abs)
	if err != nil {
		writeErr(w, r, err)
		return
	}
	if info.IsDir() {
		idx := filepath.Join(abs, "index.html")
		if _, ierr := os.Stat(idx); ierr != nil {
			writeErr(w, r, errf(404, "not_found", "目录下没有 index.html"))
			return
		}
		abs = idx
	}
	ext := strings.ToLower(filepath.Ext(abs))
	if maybeServeBridgedHTML(w, r, abs, ext) {
		return
	}
	if ext == ".mjs" || ext == ".js" {
		w.Header().Set("Content-Type", "application/javascript; charset=utf-8")
	} else if ext == ".svg" {
		w.Header().Set("Content-Type", "image/svg+xml; charset=utf-8")
	} else if ctype := mime.TypeByExtension(ext); ctype != "" {
		w.Header().Set("Content-Type", ctype)
	}
	f, oerr := os.Open(abs)
	if oerr != nil {
		writeErr(w, r, oerr)
		return
	}
	defer f.Close()
	w.Header().Set("Cache-Control", "no-cache")
	http.ServeContent(w, r, filepath.Base(abs), info.ModTime(), f)
}

/**
 * previewSiteOpen：为工作区里的 HTML / SVG 建一个独立回环预览端口
 *
 * 处理流程：
 * 1、校验文件类型与工作区路径，目录作为静态站点根
 * 2、同一目录复用已有端口，避免每开一个标签就占一个端口
 * 3、桌面端直接用返回的 url 加载；手机端通过 /api/preview/site/{id}/ 转发
 */
func (s *Server) previewSiteOpen(w http.ResponseWriter, r *http.Request) {
	var in struct {
		WorkspaceID string `json:"workspaceId"`
		Path        string `json:"path"`
		Base        string `json:"base"`
	}
	if err := readJSON(r, &in); err != nil {
		writeErr(w, r, err)
		return
	}
	ws, err := s.Store.Workspace(r.Context(), in.WorkspaceID)
	if err != nil {
		writeErr(w, r, err)
		return
	}
	view, err := s.openPreviewSite(ws, in.Path, in.Base)
	if err != nil && filepath.IsAbs(in.Path) && ws.ID != store.ComputerID {
		// diff 里常有会话工作区之外的绝对路径；用「此电脑」再试一次，站点端口仍只开放文件所在目录
		if computer, e := s.Store.Workspace(r.Context(), store.ComputerID); e == nil {
			if v2, e2 := s.openPreviewSite(computer, in.Path, ""); e2 == nil {
				view, err = v2, nil
			}
		}
	}
	if err != nil {
		writeErr(w, r, err)
		return
	}
	writeJSON(w, 200, view)
}

/** openPreviewSite：按 HTML / SVG 文件建站点端口，供手动打开与 Agent 自动预览共用 */
func (s *Server) openPreviewSite(ws store.Workspace, inPath, base string) (previewSiteView, error) {
	// diff 里有时给绝对路径；如果就在工作区内，先折算成相对路径，避免越权判断直接拒绝
	if filepath.IsAbs(inPath) {
		realRoot := ws.RootPath
		if r, e := filepath.EvalSymlinks(ws.RootPath); e == nil {
			realRoot = r
		}
		realPath := inPath
		if p, e := filepath.EvalSymlinks(inPath); e == nil {
			realPath = p
		}
		if previewWithin(realRoot, realPath) {
			if rel, e := filepath.Rel(realRoot, realPath); e == nil {
				inPath = filepath.ToSlash(rel)
			}
		}
	}
	// diff 里的路径相对会话目录，工作区文件里的路径相对工作区根；两个都试一下
	var abs, rel string
	candidates := []string{}
	if base = strings.TrimSpace(base); base != "" && base != "." {
		candidates = append(candidates, filepath.ToSlash(filepath.Join(base, inPath)))
	}
	candidates = append(candidates, inPath)
	for _, cand := range candidates {
		p := filepath.ToSlash(filepath.Clean(cand))
		if a, rerr := workspace.Resolve(ws.RootPath, p); rerr == nil {
			if st, serr := os.Stat(a); serr == nil && !st.IsDir() {
				abs, rel = a, p
				break
			}
		}
	}
	if abs == "" {
		return previewSiteView{}, errf(404, "not_found", "找不到文件")
	}
	switch strings.ToLower(filepath.Ext(abs)) {
	case ".html", ".htm", ".xhtml", ".shtml", ".svg":
	default:
		return previewSiteView{}, errf(400, "not_previewable", "只能预览 HTML / SVG 文件")
	}
	root, err := filepath.EvalSymlinks(filepath.Dir(abs))
	if err != nil {
		root = filepath.Dir(abs)
	}
	key := ws.ID + "\x00" + root
	mgr := s.prevMgr()
	mgr.mu.Lock()
	if site := mgr.siteByRoot[key]; site != nil {
		site.created = time.Now()
		// 同一目录下不同文件共用站点端口，但每个标签要打开自己的入口文件
		view := site.view()
		view.RelPath = rel
		view.Entry = filepath.Base(abs)
		mgr.mu.Unlock()
		return view, nil
	}
	// 预览端口只在本机回环上开放，最多保留 32 个，超出时关掉最旧的
	if len(mgr.sites) >= 32 {
		var oldest *previewSite
		for _, p := range mgr.sites {
			if oldest == nil || p.created.Before(oldest.created) {
				oldest = p
			}
		}
		if oldest != nil {
			delete(mgr.sites, oldest.id)
			delete(mgr.siteByRoot, oldest.wsID+"\x00"+oldest.rootPath)
			_ = oldest.server.Close()
		}
	}
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		mgr.mu.Unlock()
		return previewSiteView{}, err
	}
	port := ln.Addr().(*net.TCPAddr).Port
	site := &previewSite{
		id:       security.NewID(),
		wsID:     ws.ID,
		relPath:  rel,
		rootPath: root,
		entry:    filepath.Base(abs),
		url:      fmt.Sprintf("http://127.0.0.1:%d/", port),
		handler:  previewSiteHandler(root),
		created:  time.Now(),
	}
	site.server = &http.Server{Handler: site.handler, ReadHeaderTimeout: 10 * time.Second}
	mgr.sites[site.id] = site
	mgr.siteByRoot[key] = site
	mgr.mu.Unlock()
	go func() { _ = site.server.Serve(ln) }()
	return site.view(), nil
}

type previewAutoTarget struct {
	Kind    string              `json:"kind"`
	Site    *previewSiteView    `json:"site,omitempty"`
	Project *previewProjectItem `json:"project,omitempty"`
	Dev     *previewDevView     `json:"dev,omitempty"`
}

/**
 * previewAuto：Agent 一轮结束后判断有没有需要展示的网页
 *
 * 处理流程：
 * 1、取最近一轮改动文件，只关心 HTML 与前端工程源码
 * 2、优先复用正在运行的前端开发服务
 * 3、其次匹配改动的 Vue/React 工程并启动开发服务
 * 4、最后回退到改动的 HTML 文件，用独立站点端口渲染
 */
func (s *Server) previewAuto(w http.ResponseWriter, r *http.Request) {
	var in struct {
		SessionID string `json:"sessionId"`
	}
	if err := readJSON(r, &in); err != nil {
		writeErr(w, r, err)
		return
	}
	sess, err := s.Store.Session(r.Context(), in.SessionID)
	if err != nil {
		writeErr(w, r, err)
		return
	}
	ws, err := s.Store.Workspace(r.Context(), sess.WorkspaceID)
	if err != nil {
		writeErr(w, r, err)
		return
	}
	target, autoErr := s.resolvePreviewAuto(r.Context(), sess, ws)
	resp := map[string]any{"target": target}
	if autoErr != nil {
		resp["error"] = autoErr.Error()
	}
	writeJSON(w, 200, resp)
}

func (s *Server) resolvePreviewAuto(ctx context.Context, sess store.Session, ws store.Workspace) (*previewAutoTarget, error) {
	evs, err := s.Store.EventsOfType(ctx, sess.ID, "diff.summary")
	if err != nil || len(evs) == 0 {
		return nil, nil
	}
	var summary struct {
		Files []session.FileChange `json:"files"`
	}
	if json.Unmarshal(evs[len(evs)-1].Data, &summary) != nil || len(summary.Files) == 0 {
		return nil, nil
	}
	realRoot := ws.RootPath
	if real, e := filepath.EvalSymlinks(ws.RootPath); e == nil {
		realRoot = real
	}
	absCwd := ""
	if cwd, e := workspace.Resolve(ws.RootPath, sess.Cwd); e == nil {
		absCwd = cwd
	}
	type changedFile struct {
		abs     string
		web     bool
		deleted bool
		built   bool
	}
	var changed []changedFile
	for _, f := range summary.Files {
		abs := previewChangedAbs(realRoot, absCwd, f)
		if abs == "" {
			continue
		}
		changed = append(changed, changedFile{
			abs:     abs,
			web:     previewWebSource(abs),
			deleted: f.Status == "deleted" || f.Status == "D",
			built:   previewBuiltFile(abs),
		})
	}
	// diff 里也可能有工作区之外的绝对路径 HTML；单独记下来，最后用「此电脑」兜底
	var externalHTML []string
	for _, f := range summary.Files {
		p := f.Abs
		if p == "" && filepath.IsAbs(f.Path) {
			p = f.Path
		}
		if p == "" {
			continue
		}
		switch strings.ToLower(filepath.Ext(p)) {
		case ".html", ".htm":
			if st, err := os.Stat(p); err == nil && !st.IsDir() {
				externalHTML = append(externalHTML, p)
			}
		}
	}
	if len(changed) == 0 && len(externalHTML) == 0 {
		return nil, nil
	}

	// 1、已经在跑的前端服务优先，避免重复启动
	mgr := s.prevMgr()
	mgr.mu.Lock()
	var running []previewDevView
	for _, d := range mgr.devs {
		if v := d.view(); v.Running {
			running = append(running, v)
		}
	}
	mgr.mu.Unlock()
	for _, v := range running {
		dir, e := workspace.Resolve(ws.RootPath, v.RelDir)
		if e != nil {
			continue
		}
		for _, cf := range changed {
			if cf.web && !cf.deleted && !cf.built && previewWithin(dir, cf.abs) {
				vv := v
				return &previewAutoTarget{Kind: "dev", Dev: &vv}, nil
			}
		}
	}

	// 2、匹配改动的 Vue / React 等前端工程
	_, projects := scanPreviewDir(ws, pickScanRoot(absCwd, ws.RootPath))
	best := -1
	bestScore := 0
	for i := range projects {
		projAbs, e := workspace.Resolve(ws.RootPath, projects[i].RelDir)
		if e != nil {
			continue
		}
		score := 0
		for _, cf := range changed {
			if !cf.web || cf.deleted || cf.built {
				continue
			}
			if previewWithin(projAbs, cf.abs) {
				score++
			}
		}
		if score > bestScore || (score == bestScore && best >= 0 && len(projects[i].RelDir) > len(projects[best].RelDir)) {
			best, bestScore = i, score
		}
	}
	if best >= 0 && bestScore > 0 {
		p := projects[best]
		view, derr := s.startPreviewDev(ctx, ws, p.RelDir, p.DefScript)
		if derr == nil {
			// 依赖没装或脚本失败时，有构建产物就退回 dist
			if !view.Running && view.Port == 0 && p.DistPath != "" {
				if site, serr := s.openPreviewSite(ws, p.DistPath, ""); serr == nil {
					return &previewAutoTarget{Kind: "site", Site: &site}, nil
				}
			}
			pp := p
			vv := view
			return &previewAutoTarget{Kind: "dev", Project: &pp, Dev: &vv}, nil
		}
		if p.DistPath != "" {
			if site, serr := s.openPreviewSite(ws, p.DistPath, ""); serr == nil {
				return &previewAutoTarget{Kind: "site", Site: &site}, nil
			}
		}
		return nil, derr
	}

	// 3、改动的 HTML 文件（优先 index.html）
	var htmls []string
	for _, cf := range changed {
		if cf.deleted {
			continue
		}
		switch strings.ToLower(filepath.Ext(cf.abs)) {
		case ".html", ".htm":
			htmls = append(htmls, cf.abs)
		}
	}
	sort.SliceStable(htmls, func(i, j int) bool {
		ii := strings.EqualFold(filepath.Base(htmls[i]), "index.html")
		jj := strings.EqualFold(filepath.Base(htmls[j]), "index.html")
		return ii && !jj
	})
	for _, abs := range htmls {
		rel, rerr := filepath.Rel(realRoot, abs)
		if rerr != nil || strings.HasPrefix(rel, "..") {
			continue
		}
		view, serr := s.openPreviewSite(ws, filepath.ToSlash(rel), "")
		if serr == nil {
			return &previewAutoTarget{Kind: "site", Site: &view}, nil
		}
	}

	// 工作区之外的绝对路径 HTML：用「此电脑」根目录兜底，仍然只开放文件所在目录
	if len(externalHTML) > 0 {
		if computer, e := s.Store.Workspace(ctx, store.ComputerID); e == nil {
			for _, abs := range externalHTML {
				if view, serr := s.openPreviewSite(computer, abs, ""); serr == nil {
					return &previewAutoTarget{Kind: "site", Site: &view}, nil
				}
			}
		}
	}
	return nil, nil
}

func pickScanRoot(absCwd, wsRoot string) string {
	if absCwd != "" {
		if st, err := os.Stat(absCwd); err == nil && st.IsDir() {
			return absCwd
		}
	}
	return wsRoot
}

/** previewChangedAbs：把差异里的路径折算成工作区内的真实文件路径 */
func previewChangedAbs(realRoot, absCwd string, f session.FileChange) string {
	cands := make([]string, 0, 4)
	if f.Abs != "" {
		cands = append(cands, f.Abs)
	}
	if filepath.IsAbs(f.Path) {
		cands = append(cands, f.Path)
	}
	if absCwd != "" && f.Path != "" {
		cands = append(cands, filepath.Join(absCwd, filepath.FromSlash(f.Path)))
	}
	if f.Path != "" {
		cands = append(cands, filepath.Join(realRoot, filepath.FromSlash(f.Path)))
	}
	for _, cand := range cands {
		real := cand
		if p, err := filepath.EvalSymlinks(cand); err == nil {
			real = p
		}
		if !previewWithin(realRoot, real) {
			continue
		}
		if st, err := os.Stat(real); err == nil && !st.IsDir() {
			return real
		}
	}
	return ""
}

/** previewWebSource：只把网页入口和前端源码算作需要展示的改动 */
func previewWebSource(p string) bool {
	if strings.EqualFold(filepath.Base(p), "package.json") {
		return true
	}
	switch strings.ToLower(filepath.Ext(p)) {
	case ".html", ".htm", ".css", ".scss", ".sass", ".less",
		".js", ".mjs", ".cjs", ".jsx", ".ts", ".tsx", ".vue", ".svelte", ".astro", ".mdx":
		return true
	}
	return false
}

func previewBuiltFile(p string) bool {
	dir := filepath.ToSlash(filepath.Dir(p))
	for _, seg := range strings.Split(dir, "/") {
		switch seg {
		case "dist", "build", ".next", ".nuxt", ".output":
			return true
		}
	}
	return false
}

/** previewSiteServe：给手机端转发静态预览端口，路径保持站点根语义 */
func (s *Server) previewSiteServe(w http.ResponseWriter, r *http.Request) {
	mgr := s.prevMgr()
	mgr.mu.Lock()
	site := mgr.sites[r.PathValue("id")]
	mgr.mu.Unlock()
	if site == nil {
		writeErr(w, r, errf(404, "not_found", "预览已过期，请重新打开"))
		return
	}
	req := r.Clone(r.Context())
	req.URL.Path = "/" + strings.TrimPrefix(r.PathValue("path"), "/")
	req.URL.RawPath = ""
	site.handler.ServeHTTP(w, req)
}

/** previewSiteHandler：按站点根目录提供文件，目录无 index.html 时返回 404；无扩展名路径回退到 index.html */
func previewSiteHandler(root string) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Cache-Control", "no-cache")
		clean := path.Clean("/" + r.URL.Path)
		abs := filepath.Join(root, filepath.FromSlash(clean))
		real, err := filepath.EvalSymlinks(abs)
		if err != nil {
			// 前端路由没有对应文件时回退到站点首页，交给前端路由处理
			if filepath.Ext(clean) == "" {
				if idx, ierr := filepath.EvalSymlinks(filepath.Join(root, "index.html")); ierr == nil && previewWithin(root, idx) {
					servePreviewSiteFile(w, r, idx)
					return
				}
			}
			http.NotFound(w, r)
			return
		}
		if !previewWithin(root, real) {
			http.NotFound(w, r)
			return
		}
		st, serr := os.Stat(real)
		if serr != nil {
			http.NotFound(w, r)
			return
		}
		if st.IsDir() {
			if !strings.HasSuffix(r.URL.Path, "/") {
				http.Redirect(w, r, r.URL.Path+"/", http.StatusMovedPermanently)
				return
			}
			idx, ierr := filepath.EvalSymlinks(filepath.Join(real, "index.html"))
			if ierr != nil || !previewWithin(root, idx) {
				http.NotFound(w, r)
				return
			}
			servePreviewSiteFile(w, r, idx)
			return
		}
		servePreviewSiteFile(w, r, real)
	})
}

func servePreviewSiteFile(w http.ResponseWriter, r *http.Request, abs string) {
	if maybeServeBridgedHTML(w, r, abs, strings.ToLower(filepath.Ext(abs))) {
		return
	}
	http.ServeFile(w, r, abs)
}

const previewDocBridgeScript = `<script data-pd-bridge="1">(function(){
if(window.parent===window)return;
var lastItems=[],tocNodes=[],scrollRaf=0,readyTimer=0;
function norm(s){return String(s||'').replace(/\s+/g,' ').trim().toLowerCase();}
function normTight(s){return String(s||'').replace(/\s+/g,'').toLowerCase();}
function escRe(s){return s.replace(/[.*+?^${}()|[\]\\]/g,'\\$&');}
function collectToc(){
  var hs=document.querySelectorAll('h1,h2,h3,h4,h5,h6');
  tocNodes=[];
  var out=[];
  for(var i=0;i<hs.length;i++){
    var el=hs[i],txt=(el.innerText||el.textContent||'').replace(/\s+/g,' ').trim();
    if(!txt)continue;
    tocNodes.push(el);
    out.push({index:tocNodes.length-1,level:parseInt(el.tagName.slice(1),10)||1,text:txt.slice(0,120)});
  }
  return out;
}
function scrollMetrics(){
  var se=document.scrollingElement||document.documentElement||document.body;
  return {
    scrollTop:se?se.scrollTop:(window.pageYOffset||0),
    scrollLeft:se?se.scrollLeft:(window.pageXOffset||0),
    scrollHeight:se?se.scrollHeight:0,
    clientHeight:se?se.clientHeight:(window.innerHeight||0)
  };
}
function findBlock(target){
  var blocks=document.querySelectorAll('h1,h2,h3,h4,h5,h6,p,li,blockquote,pre,td,th,dt,dd,figcaption');
  var nt=norm(target);
  if(!blocks.length||!nt)return null;
  var shortT=nt.slice(0,Math.min(24,nt.length));
  for(var i=0;i<blocks.length;i++){
    var bt=norm(blocks[i].innerText||blocks[i].textContent);
    if(bt&&(bt.indexOf(nt)>=0||nt.indexOf(bt)>=0))return blocks[i];
  }
  if(shortT.length>=4){
    for(var j=0;j<blocks.length;j++){
      var bt2=norm(blocks[j].innerText||blocks[j].textContent);
      if(bt2&&bt2.indexOf(shortT)>=0)return blocks[j];
    }
  }
  var words=nt.split(/[^a-z0-9\u4e00-\u9fff]+/).filter(function(w){return w.length>=2;});
  var best=null,bestScore=0;
  for(var k=0;k<blocks.length;k++){
    var bt3=norm(blocks[k].innerText||blocks[k].textContent);
    if(!bt3)continue;
    var score=0;
    for(var w=0;w<words.length;w++){if(bt3.indexOf(words[w])>=0)score++;}
    if(score>bestScore){bestScore=score;best=blocks[k];}
  }
  return bestScore>0?best:null;
}
function measureAnchor(anchorText){
  var target=String(anchorText||'').trim();
  if(!target||!document.body)return null;
  var walker=document.createTreeWalker(document.body,NodeFilter.SHOW_TEXT,{
    acceptNode:function(node){
      if(!node.nodeValue||!node.nodeValue.length)return NodeFilter.FILTER_REJECT;
      var p=node.parentElement;
      if(!p||p.closest('script,style,noscript,template'))return NodeFilter.FILTER_REJECT;
      return NodeFilter.FILTER_ACCEPT;
    }
  });
  var nodes=[],full='',node;
  while((node=walker.nextNode())){
    nodes.push({node:node,start:full.length,end:full.length+node.nodeValue.length});
    full+=node.nodeValue;
  }
  if(!full)return null;
  function findNode(pos){
    var lo=0,hi=nodes.length-1,ans=0;
    while(lo<=hi){
      var mid=(lo+hi)>>1;
      if(nodes[mid].start<=pos){ans=mid;lo=mid+1;}else{hi=mid-1;}
    }
    return nodes[ans];
  }
  var startPos=-1,endPos=-1;
  var parts=target.split(/\s+/).filter(Boolean).map(escRe);
  if(parts.length){
    try{
      var m=new RegExp(parts.join('\\s+'),'i').exec(full);
      if(m){startPos=m.index;endPos=m.index+Math.max(1,m[0].length-1);}
    }catch(_){}
  }
  if(startPos<0){
    var nt=normTight(target);
    if(nt.length>=2){
      var map=[],ns='';
      for(var i=0;i<full.length;i++){
        var ch=full[i];
        if(!/\s/.test(ch)){map.push(i);ns+=ch.toLowerCase();}
      }
      var idx=ns.indexOf(nt);
      if(idx>=0&&idx+nt.length-1<map.length){
        startPos=map[idx];
        endPos=map[idx+nt.length-1];
      }
    }
  }
  if(startPos>=0){
    var sn=findNode(startPos),en=findNode(endPos);
    try{
      var range=document.createRange();
      range.setStart(sn.node,Math.max(0,Math.min(sn.node.nodeValue.length,startPos-sn.start)));
      range.setEnd(en.node,Math.max(0,Math.min(en.node.nodeValue.length,endPos-en.start+1)));
      var rects=range.getClientRects();
      var rect=rects&&rects.length?rects[rects.length-1]:range.getBoundingClientRect();
      if(rect&&(rect.width||rect.height))return {left:rect.right,top:rect.top};
    }catch(_){}
  }
  var blk=findBlock(target);
  if(!blk)return null;
  var br=blk.getBoundingClientRect();
  return (br&&(br.width||br.height))?{left:br.right,top:br.top}:null;
}
function postRects(seq){
  var out=[];
  for(var i=0;i<lastItems.length;i++){
    var it=lastItems[i],pos=measureAnchor(it.anchorText);
    if(pos)out.push({id:it.id,left:pos.left,top:pos.top});
  }
  var m=scrollMetrics();
  window.parent.postMessage({type:'pd-web-rects',seq:seq||0,rects:out,scrollTop:m.scrollTop,scrollLeft:m.scrollLeft,scrollHeight:m.scrollHeight,clientHeight:m.clientHeight},'*');
}
function scheduleRects(){
  if(scrollRaf)return;
  scrollRaf=requestAnimationFrame(function(){scrollRaf=0;postRects(0);});
}
function postReady(){
  var m=scrollMetrics();
  window.parent.postMessage({type:'pd-web-ready',toc:collectToc(),scrollTop:m.scrollTop,scrollLeft:m.scrollLeft,scrollHeight:m.scrollHeight,clientHeight:m.clientHeight},'*');
  if(lastItems.length)postRects(0);
}
function blockCtxFromTarget(target){
  var blk=target&&target.closest?target.closest('p,li,h1,h2,h3,h4,h5,h6,blockquote,tr,td,th,pre,dt,dd,figcaption'):null;
  if(!blk&&target&&target.closest){
    var cand=target.closest('div,section,article');
    if(cand&&cand!==document.body&&(cand.innerText||'').trim().length<=1200)blk=cand;
  }
  if(!blk)return {anchor:'',before:'',after:''};
  var list=Array.prototype.slice.call(document.querySelectorAll('h1,h2,h3,h4,h5,h6,p,li,blockquote,pre,td,th'));
  var idx=list.indexOf(blk);
  var anchor=(blk.innerText||blk.textContent||'').trim();
  if(idx<0)return {anchor:anchor,before:'',after:''};
  var b=list.slice(Math.max(0,idx-3),idx).map(function(x){return (x.innerText||x.textContent||'').trim();}).filter(Boolean).join('\n');
  var a=list.slice(idx+1,idx+4).map(function(x){return (x.innerText||x.textContent||'').trim();}).filter(Boolean).join('\n');
  return {anchor:anchor,before:b,after:a};
}
window.addEventListener('message',function(e){
  var d=e.data;
  if(!d||typeof d!=='object')return;
  if(d.type==='pd-web-locate'){lastItems=Array.isArray(d.items)?d.items:[];postRects(d.seq||0);}
  else if(d.type==='pd-web-jump-heading'){
    var el=tocNodes[d.index];
    if(el){el.scrollIntoView({behavior:'smooth',block:'start'});scheduleRects();}
  }else if(d.type==='pd-web-jump-anchor'){
    var blk=findBlock(d.anchorText);
    if(blk){blk.scrollIntoView({behavior:'smooth',block:'center'});scheduleRects();}
  }else if(d.type==='pd-web-scroll-by'){
    var se=document.scrollingElement||document.documentElement||document.body;
    if(se)se.scrollBy({top:+d.deltaY||0,behavior:'smooth'});
    scheduleRects();
  }
});
document.addEventListener('contextmenu',function(e){
  var selObj=window.getSelection();
  var sel=selObj?String(selObj).trim():'';
  var ctx=blockCtxFromTarget(e.target);
  var txt=sel||ctx.anchor;
  if(!txt)return;
  e.preventDefault();
  window.parent.postMessage({type:'pd-web-contextmenu',selected:sel,targetText:txt,before:ctx.before,after:ctx.after,clientX:e.clientX,clientY:e.clientY},'*');
});
document.addEventListener('dblclick',function(e){
  if(e.target&&e.target.closest&&e.target.closest('button,a,input,select,textarea,label'))return;
  var ctx=blockCtxFromTarget(e.target);
  if(ctx.anchor)window.parent.postMessage({type:'pd-web-dblclick',anchor:ctx.anchor,before:ctx.before,after:ctx.after},'*');
});
document.addEventListener('pointerdown',function(){
  window.parent.postMessage({type:'pd-web-outside-tap'},'*');
},true);
window.addEventListener('scroll',scheduleRects,true);
window.addEventListener('resize',scheduleRects);
if(document.readyState==='loading'){document.addEventListener('DOMContentLoaded',postReady);}else{postReady();}
window.addEventListener('load',postReady);
if(typeof MutationObserver==='function'&&document.documentElement){
  new MutationObserver(function(){
    clearTimeout(readyTimer);
    readyTimer=setTimeout(postReady,180);
  }).observe(document.documentElement,{childList:true,subtree:true,characterData:true});
}
})();</script>`

/** maybeServeBridgedHTML：管理页以文档模式嵌入 HTML 时按 _pd_bridge=1 注入轻量坐标与右键桥接脚本 */
func maybeServeBridgedHTML(w http.ResponseWriter, r *http.Request, abs, ext string) bool {
	if r.URL.Query().Get("_pd_bridge") != "1" {
		return false
	}
	switch ext {
	case ".html", ".htm", ".xhtml", ".shtml":
	default:
		return false
	}
	info, err := os.Stat(abs)
	if err != nil || info.IsDir() || info.Size() > 16<<20 {
		return false
	}
	raw, err := os.ReadFile(abs)
	if err != nil {
		return false
	}
	html := string(raw)
	low := strings.ToLower(html)
	var out string
	if idx := strings.LastIndex(low, "</body>"); idx >= 0 {
		out = html[:idx] + previewDocBridgeScript + html[idx:]
	} else if idx := strings.LastIndex(low, "</html>"); idx >= 0 {
		out = html[:idx] + previewDocBridgeScript + html[idx:]
	} else {
		out = html + previewDocBridgeScript
	}
	w.Header().Set("Content-Type", "text/html; charset=utf-8")
	w.Header().Set("Cache-Control", "no-cache")
	_, _ = io.WriteString(w, out)
	return true
}

/** previewWithin：判断 target 是否在 base 目录内，防止站点目录里的软链接把文件带出工作区 */
func previewWithin(base, target string) bool {
	rel, err := filepath.Rel(base, target)
	if err != nil {
		return false
	}
	return rel == "." || (rel != ".." && !strings.HasPrefix(rel, ".."+string(filepath.Separator)))
}

func previewAPIPrefix(reqPath string) string {
	if strings.HasPrefix(reqPath, "/admin/p/") {
		return "/admin/p"
	}
	return ""
}

func stripFrameHeaders(h http.Header) {
	h.Del("X-Frame-Options")
	csp := h.Get("Content-Security-Policy")
	if csp != "" {
		parts := strings.Split(csp, ";")
		kept := make([]string, 0, len(parts))
		for _, part := range parts {
			if strings.HasPrefix(strings.ToLower(strings.TrimSpace(part)), "frame-ancestors") {
				continue
			}
			kept = append(kept, part)
		}
		if len(kept) > 0 {
			h.Set("Content-Security-Policy", strings.Join(kept, ";"))
		} else {
			h.Del("Content-Security-Policy")
		}
	}
	h.Del("Content-Security-Policy-Report-Only")
}

/** previewPortProxy：反代本机开发端口（支持 HTTP 与 Vite/Webpack WebSocket 热更新） */
func (s *Server) previewPortProxy(w http.ResponseWriter, r *http.Request) {
	portStr := r.PathValue("port")
	port, err := strconv.Atoi(portStr)
	if err != nil || port < 1024 || port > 65535 {
		writeErr(w, r, errf(400, "bad_port", "端口号无效"))
		return
	}
	target := &url.URL{Scheme: "http", Host: net.JoinHostPort("127.0.0.1", portStr)}
	prefix := previewAPIPrefix(r.URL.Path)
	mount := prefix + "/api/preview/port/" + portStr
	rest := "/" + strings.TrimPrefix(r.PathValue("path"), "/")

	proxy := httputil.NewSingleHostReverseProxy(target)
	origDir := proxy.Director
	proxy.Director = func(req *http.Request) {
		origDir(req)
		req.URL.Scheme = "http"
		req.URL.Host = target.Host
		req.URL.Path = rest
		req.URL.RawPath = ""
		req.Host = target.Host
	}
	proxy.ModifyResponse = func(resp *http.Response) error {
		stripFrameHeaders(resp.Header)
		if loc := resp.Header.Get("Location"); loc != "" {
			if u, perr := url.Parse(loc); perr == nil && (u.Host == "" || strings.HasPrefix(u.Host, "localhost:") || strings.HasPrefix(u.Host, "127.0.0.1:")) {
				p := u.Path
				if !strings.HasPrefix(p, "/") {
					p = "/" + p
				}
				u.Scheme = ""
				u.Host = ""
				u.Path = mount + p
				resp.Header.Set("Location", u.String())
			}
		}
		return nil
	}
	proxy.ErrorHandler = func(rw http.ResponseWriter, req *http.Request, perr error) {
		http.Error(rw, "无法连接到本机服务端口 "+portStr+"："+perr.Error(), http.StatusBadGateway)
	}
	proxy.ServeHTTP(w, r)
}

var previewHTTPClient = &http.Client{
	Timeout: 20 * time.Second,
	Transport: &http.Transport{
		Proxy:               http.ProxyFromEnvironment,
		MaxIdleConns:        20,
		IdleConnTimeout:     30 * time.Second,
		TLSHandshakeTimeout: 10 * time.Second,
	},
}

/** previewWebProxy：代理外部网站（如百度），支持手机/电脑 UA 切换并解除 iframe 限制 */
func (s *Server) previewWebProxy(w http.ResponseWriter, r *http.Request) {
	rawURL := strings.TrimSpace(r.URL.Query().Get("url"))
	if rawURL == "" {
		writeErr(w, r, errf(400, "bad_url", "缺少目标网址"))
		return
	}
	u, err := url.Parse(rawURL)
	if err != nil || (u.Scheme != "http" && u.Scheme != "https") || u.Host == "" {
		writeErr(w, r, errf(400, "bad_url", "只支持 http / https 网址"))
		return
	}
	uaMode := r.URL.Query().Get("ua")
	ua := previewMobileUA
	if uaMode == "desktop" {
		ua = previewDesktopUA
	}

	var body io.Reader
	if r.Body != nil && (r.Method == http.MethodPost || r.Method == http.MethodPut) {
		body = r.Body
	}
	req, err := http.NewRequestWithContext(r.Context(), r.Method, u.String(), body)
	if err != nil {
		writeErr(w, r, err)
		return
	}
	req.Header.Set("User-Agent", ua)
	if acc := r.Header.Get("Accept"); acc != "" {
		req.Header.Set("Accept", acc)
	} else {
		req.Header.Set("Accept", "text/html,application/xhtml+xml,application/xml;q=0.9,image/webp,*/*;q=0.8")
	}
	req.Header.Set("Accept-Language", "zh-CN,zh;q=0.9,en;q=0.8")
	if ct := r.Header.Get("Content-Type"); ct != "" {
		req.Header.Set("Content-Type", ct)
	}

	resp, err := previewHTTPClient.Do(req)
	if err != nil {
		w.Header().Set("Content-Type", "text/html; charset=utf-8")
		w.WriteHeader(http.StatusBadGateway)
		_, _ = io.WriteString(w, "<!doctype html><html><body style='font-family:sans-serif;padding:24px;color:#333'><h3>网页加载失败</h3><p>"+htmlEscape(err.Error())+"</p></body></html>")
		return
	}
	defer resp.Body.Close()

	for k, vals := range resp.Header {
		low := strings.ToLower(k)
		if low == "content-length" || low == "content-encoding" || low == "transfer-encoding" || low == "set-cookie" {
			continue
		}
		for _, v := range vals {
			w.Header().Add(k, v)
		}
	}
	stripFrameHeaders(w.Header())
	w.Header().Set("X-PD-Final-URL", resp.Request.URL.String())

	ctype := strings.ToLower(resp.Header.Get("Content-Type"))
	if strings.Contains(ctype, "text/html") {
		raw, _ := io.ReadAll(io.LimitReader(resp.Body, 8<<20))
		proxyBase := previewAPIPrefix(r.URL.Path) + "/api/preview/web?ua=" + url.QueryEscape(uaMode) + "&url="
		injected := injectWebProxyRuntime(raw, resp.Request.URL.String(), proxyBase)
		w.WriteHeader(resp.StatusCode)
		_, _ = w.Write(injected)
		return
	}
	w.WriteHeader(resp.StatusCode)
	_, _ = io.Copy(w, resp.Body)
}

func htmlEscape(s string) string {
	r := strings.NewReplacer("&", "&amp;", "<", "&lt;", ">", "&gt;", `"`, "&quot;")
	return r.Replace(s)
}

func injectWebProxyRuntime(raw []byte, finalURL, proxyPrefix string) []byte {
	baseHTML := `<base href="` + htmlEscape(finalURL) + `">`
	hookJS := `<script>(function(){var PB=` + mustJSONString(proxyPrefix) + `;var CUR=` + mustJSONString(finalURL) + `;
function wrap(u){try{var abs=new URL(u,CUR).href;if(/^https?:\/\//i.test(abs))return PB+encodeURIComponent(abs);}catch(e){}return u;}
document.addEventListener('click',function(e){var a=e.target&&e.target.closest?e.target.closest('a[href]'):null;if(!a)return;var h=a.getAttribute('href')||'';if(!h||h[0]==='#'||/^javascript:/i.test(h))return;e.preventDefault();location.href=wrap(h);},true);
document.addEventListener('submit',function(e){var f=e.target;if(!f||!f.tagName)return;var act=f.getAttribute('action')||CUR;var m=(f.getAttribute('method')||'get').toUpperCase();if(m==='GET'){e.preventDefault();var u=new URL(act,CUR);new FormData(f).forEach(function(v,k){u.searchParams.set(k,String(v));});location.href=wrap(u.href);}},true);
window.open=function(u){if(u){location.href=wrap(u);}return null;};
})();</script>`
	s := string(raw)
	if !baseTagRe.MatchString(s) {
		if loc := headTagRe.FindStringIndex(s); loc != nil {
			return []byte(s[:loc[1]] + baseHTML + hookJS + s[loc[1]:])
		}
		return bytes.Join([][]byte{[]byte(baseHTML + hookJS), raw}, nil)
	}
	return []byte(hookJS + s)
}

func mustJSONString(s string) string {
	b, _ := json.Marshal(s)
	return string(b)
}
