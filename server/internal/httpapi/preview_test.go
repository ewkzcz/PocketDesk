package httpapi

import (
	"context"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/ewkzcz/pocketdesk/server/internal/agent"
	"github.com/ewkzcz/pocketdesk/server/internal/security"
	"github.com/ewkzcz/pocketdesk/server/internal/session"
	"github.com/ewkzcz/pocketdesk/server/internal/store"
)

func TestAutoApproveDefaultAndConfigAPI(t *testing.T) {
	s := newTestServer(t)
	s.Identity = &security.Identity{Fingerprint: "test-fp"}
	wsRoot := t.TempDir()
	ws := store.Workspace{ID: "ws1", Name: "demo", RootPath: wsRoot}
	if err := s.Store.SaveWorkspace(context.Background(), ws); err != nil {
		t.Fatal(err)
	}
	s.Sessions = session.New(session.Deps{
		Store:    s.Store,
		Hub:      s.Hub,
		Config:   s.Cfg.Get,
		Home:     func() string { return t.TempDir() },
		Registry: agent.NewRegistry(agent.ClaudeDriver{}),
	})
	h := s.AdminHandler()

	// 1、未显式传 autoApprove 时，默认完全权限为 true
	rec := adminReq(t, h, "POST", "/admin/p/api/sessions", map[string]any{
		"kind":        "claude",
		"workspaceId": "ws1",
		"cwd":         ".",
	})
	if rec.Code != 201 {
		t.Fatalf("create session status=%d body=%s", rec.Code, rec.Body.String())
	}
	var created store.Session
	if err := json.Unmarshal(rec.Body.Bytes(), &created); err != nil {
		t.Fatal(err)
	}
	if !created.AutoApprove {
		t.Fatalf("期望默认 autoApprove=true，实际 %v", created.AutoApprove)
	}

	// 2、在 AI 身份设置里关闭某个 Agent 的默认完全权限后，新建会话继承为 false
	rec = adminReq(t, h, "PUT", "/admin/p/api/agents/claude/auto-approve", map[string]any{"autoApprove": false})
	if rec.Code != 200 {
		t.Fatalf("put auto-approve status=%d body=%s", rec.Code, rec.Body.String())
	}
	rec = adminReq(t, h, "POST", "/admin/p/api/sessions", map[string]any{
		"kind":        "claude",
		"workspaceId": "ws1",
		"cwd":         ".",
	})
	if rec.Code != 201 {
		t.Fatalf("create second session status=%d", rec.Code)
	}
	var created2 store.Session
	_ = json.Unmarshal(rec.Body.Bytes(), &created2)
	if created2.AutoApprove {
		t.Fatalf("期望继承配置 autoApprove=false，实际 %v", created2.AutoApprove)
	}

	// 3、验证 /api/host 暴露 autoApprove 映射
	rec = adminReq(t, h, "GET", "/admin/p/api/host", nil)
	if rec.Code != 200 {
		t.Fatalf("host status=%d", rec.Code)
	}
	var hostDoc map[string]any
	_ = json.Unmarshal(rec.Body.Bytes(), &hostDoc)
	aa, _ := hostDoc["autoApprove"].(map[string]any)
	if aa == nil || aa["claude"] != false || aa["codex"] != true {
		t.Fatalf("host autoApprove 异常: %v", aa)
	}
}

func TestPreviewDiscoverAndStaticServe(t *testing.T) {
	s := newTestServer(t)
	wsRoot := t.TempDir()
	// 构造 HTML / SVG / Mermaid 文件与 Vue 项目 + dist
	_ = os.WriteFile(filepath.Join(wsRoot, "index.html"), []byte("<!doctype html><h1>Hi</h1>"), 0o644)
	_ = os.WriteFile(filepath.Join(wsRoot, "chart.svg"), []byte("<svg></svg>"), 0o644)
	_ = os.WriteFile(filepath.Join(wsRoot, "flow.mmd"), []byte("graph TD; A-->B;"), 0o644)
	vueDir := filepath.Join(wsRoot, "web-app")
	_ = os.MkdirAll(filepath.Join(vueDir, "dist"), 0o755)
	_ = os.WriteFile(filepath.Join(vueDir, "package.json"), []byte(`{"name":"my-vue","scripts":{"dev":"vite","build":"vite build"},"dependencies":{"vue":"^3.5.0"}}`), 0o644)
	_ = os.WriteFile(filepath.Join(vueDir, "dist", "index.html"), []byte("<!doctype html><div id='app'></div>"), 0o644)

	if err := s.Store.SaveWorkspace(context.Background(), store.Workspace{ID: "ws1", Name: "demo", RootPath: wsRoot}); err != nil {
		t.Fatal(err)
	}
	h := s.AdminHandler()

	rec := adminReq(t, h, "GET", "/admin/p/api/preview/discover?ws=ws1", nil)
	if rec.Code != 200 {
		t.Fatalf("discover status=%d body=%s", rec.Code, rec.Body.String())
	}
	var res struct {
		Files    []previewFileItem    `json:"files"`
		Projects []previewProjectItem `json:"projects"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &res); err != nil {
		t.Fatal(err)
	}
	if len(res.Files) != 2 {
		t.Fatalf("只应发现 index.html 与 dist/index.html，实际 %+v", res.Files)
	}
	for _, f := range res.Files {
		if f.Kind != "html" {
			t.Fatalf("预览列表只保留 HTML，实际 %+v", f)
		}
	}
	if len(res.Projects) != 1 || res.Projects[0].Framework != "Vue" || res.Projects[0].DistPath != "web-app/dist/index.html" {
		t.Fatalf("期望发现 Vue 工程与 dist，实际 %+v", res.Projects)
	}

	// 静态文件托管
	rec = adminReq(t, h, "GET", "/admin/p/api/preview/ws/ws1/web-app/dist/index.html", nil)
	if rec.Code != 200 || !strings.Contains(rec.Body.String(), "<div id='app'>") {
		t.Fatalf("static serve failed status=%d body=%s", rec.Code, rec.Body.String())
	}

	// 拒绝越权路径与无效端口
	req := httptest.NewRequest("GET", "http://127.0.0.1/admin/p/api/preview/port/80/index.html", nil)
	req.RemoteAddr = "127.0.0.1:12345"
	req.Header.Set("X-PD-Key", s.AdminKey)
	rec2 := httptest.NewRecorder()
	h.ServeHTTP(rec2, req)
	if rec2.Code != http.StatusBadRequest {
		t.Fatalf("低端口应拒绝，实际 %d", rec2.Code)
	}
}

func TestPreviewAutoPicksStaticPageAndRunningProject(t *testing.T) {
	s := newTestServer(t)
	defer s.StopAllPreviews()
	wsRoot := t.TempDir()
	siteDir := filepath.Join(wsRoot, "site")
	_ = os.MkdirAll(filepath.Join(siteDir, "assets"), 0o755)
	_ = os.WriteFile(filepath.Join(siteDir, "index.html"), []byte(`<!doctype html><script src="/assets/app.js"></script>`), 0o644)
	_ = os.WriteFile(filepath.Join(siteDir, "assets", "app.js"), []byte("ok"), 0o644)
	// 前端工程：只注册一个“已运行”的开发服务，避免测试真的 npm run dev
	projDir := filepath.Join(wsRoot, "web")
	_ = os.MkdirAll(filepath.Join(projDir, "src"), 0o755)
	_ = os.WriteFile(filepath.Join(projDir, "package.json"), []byte(`{"name":"web","scripts":{"dev":"vite"},"dependencies":{"vue":"^3"}}`), 0o644)
	_ = os.WriteFile(filepath.Join(projDir, "src", "App.vue"), []byte("<template></template>"), 0o644)
	_ = os.WriteFile(filepath.Join(wsRoot, "chart.svg"), []byte("<svg/>"), 0o644)
	if err := s.Store.SaveWorkspace(context.Background(), store.Workspace{ID: "ws1", Name: "demo", RootPath: wsRoot}); err != nil {
		t.Fatal(err)
	}
	ctx := context.Background()
	if _, err := s.Store.CreateSession(ctx, store.Session{ID: "s-auto", Kind: "claude", WorkspaceID: "ws1", Cwd: ".", State: "idle"}); err != nil {
		t.Fatal(err)
	}
	h := s.AdminHandler()
	addDiff := func(path string) {
		if _, err := s.Store.AppendEvent(ctx, "s-auto", "diff.summary", map[string]any{"files": []session.FileChange{{Path: path, Status: "modified"}}}); err != nil {
			t.Fatal(err)
		}
	}
	autoPreview := func() *previewAutoTarget {
		rec := adminReq(t, h, "POST", "/admin/p/api/preview/auto", map[string]any{"sessionId": "s-auto"})
		if rec.Code != 200 {
			t.Fatalf("auto preview status=%d body=%s", rec.Code, rec.Body.String())
		}
		var res struct {
			Target *previewAutoTarget `json:"target"`
			Error  string             `json:"error"`
		}
		_ = json.Unmarshal(rec.Body.Bytes(), &res)
		if res.Error != "" {
			t.Fatalf("auto preview error: %s", res.Error)
		}
		return res.Target
	}

	// 1、只改 HTML：返回独立站点，根路径依赖可取到
	addDiff("site/index.html")
	target := autoPreview()
	if target == nil || target.Kind != "site" || target.Site == nil || target.Site.Entry != "index.html" {
		t.Fatalf("期望静态页面目标，实际 %+v", target)
	}
	if resp, err := http.Get(target.Site.URL + "assets/app.js"); err != nil || resp.StatusCode != 200 {
		t.Fatalf("站点依赖不可用: %v %v", err, resp)
	} else {
		_ = resp.Body.Close()
	}

	// 2、改前端源码：复用已经运行的服务，不重复启动
	s.prevMgr().mu.Lock()
	s.prevMgr().devs["dev1"] = &managedDevServer{id: "dev1", name: "web", wsID: "ws1", relDir: "web", script: "dev", port: 5173, running: true}
	s.prevMgr().mu.Unlock()
	addDiff("web/src/App.vue")
	target = autoPreview()
	if target == nil || target.Kind != "dev" || target.Dev == nil || target.Dev.Port != 5173 {
		t.Fatalf("期望复用开发服务，实际 %+v", target)
	}

	// 3、只改 SVG 不触发预览
	addDiff("chart.svg")
	if target = autoPreview(); target != nil {
		t.Fatalf("SVG 不应触发预览，实际 %+v", target)
	}
}

func TestPreviewSiteWithRootAbsoluteDependencies(t *testing.T) {
	s := newTestServer(t)
	defer s.StopAllPreviews()
	wsRoot := t.TempDir()
	siteDir := filepath.Join(wsRoot, "site")
	if err := os.MkdirAll(filepath.Join(siteDir, "assets"), 0o755); err != nil {
		t.Fatal(err)
	}
	// 页面使用根路径引用 JS/CSS，模拟 Vite / React 构建产物
	html := `<!doctype html><html><head><link rel="stylesheet" href="/style.css"></head><body><div id="app"></div><script type="module" src="/assets/app.js"></script></body></html>`
	_ = os.WriteFile(filepath.Join(siteDir, "index.html"), []byte(html), 0o644)
	_ = os.WriteFile(filepath.Join(siteDir, "style.css"), []byte("body{color:#123}"), 0o644)
	_ = os.WriteFile(filepath.Join(siteDir, "assets", "app.js"), []byte("window.pdPreviewOK=true;"), 0o644)
	if err := s.Store.SaveWorkspace(context.Background(), store.Workspace{ID: "ws1", Name: "demo", RootPath: wsRoot}); err != nil {
		t.Fatal(err)
	}
	h := s.AdminHandler()

	rec := adminReq(t, h, "POST", "/admin/p/api/preview/site", map[string]any{"workspaceId": "ws1", "path": "site/index.html"})
	if rec.Code != 200 {
		t.Fatalf("open preview site status=%d body=%s", rec.Code, rec.Body.String())
	}
	var site previewSiteView
	if err := json.Unmarshal(rec.Body.Bytes(), &site); err != nil {
		t.Fatal(err)
	}
	if site.ID == "" || site.Entry != "index.html" || site.URL == "" {
		t.Fatalf("preview site 返回异常: %+v", site)
	}

	// 1、桌面端独立端口：/assets 与 /style.css 这类根路径必须能取到
	for _, tc := range []struct {
		path string
		want string
	}{
		{site.Entry, "id=\"app\""},
		{"assets/app.js", "pdPreviewOK"},
		{"style.css", "color:#123"},
	} {
		resp, err := http.Get(site.URL + tc.path)
		if err != nil {
			t.Fatalf("GET %s: %v", tc.path, err)
		}
		body, _ := io.ReadAll(resp.Body)
		_ = resp.Body.Close()
		if resp.StatusCode != 200 || !strings.Contains(string(body), tc.want) {
			t.Fatalf("GET %s status=%d body=%s", tc.path, resp.StatusCode, body)
		}
	}
	if resp, err := http.Get(site.URL + "assets/"); err != nil || resp.StatusCode != http.StatusNotFound {
		t.Fatalf("目录不应列出，status=%v err=%v", resp.StatusCode, err)
	} else {
		_ = resp.Body.Close()
	}

	// 2、手机端通过主服务的认证路径转发，保持同样的根路径语义
	rec = adminReq(t, h, "GET", "/admin/p/api/preview/site/"+site.ID+"/assets/app.js", nil)
	if rec.Code != 200 || !strings.Contains(rec.Body.String(), "pdPreviewOK") {
		t.Fatalf("手机预览转发失败 status=%d body=%s", rec.Code, rec.Body.String())
	}

	// 同一目录下换一个入口文件时复用端口，但入口要跟着变
	_ = os.WriteFile(filepath.Join(siteDir, "other.html"), []byte("<h1>other</h1>"), 0o644)
	rec = adminReq(t, h, "POST", "/admin/p/api/preview/site", map[string]any{"workspaceId": "ws1", "path": "site/other.html"})
	if rec.Code != 200 {
		t.Fatalf("open second preview site status=%d body=%s", rec.Code, rec.Body.String())
	}
	var site2 previewSiteView
	_ = json.Unmarshal(rec.Body.Bytes(), &site2)
	if site2.ID != site.ID || site2.Entry != "other.html" {
		t.Fatalf("同目录应复用端口并更新入口，实际 %+v", site2)
	}

	// 绝对路径但位于工作区内时也要能预览（diff 记录常给绝对路径）
	rec = adminReq(t, h, "POST", "/admin/p/api/preview/site", map[string]any{"workspaceId": "ws1", "path": filepath.Join(siteDir, "index.html")})
	if rec.Code != 200 {
		t.Fatalf("工作区内绝对路径预览失败 status=%d body=%s", rec.Code, rec.Body.String())
	}

	// 工作区之外的绝对路径：退回「此电脑」根目录预览，仍然能加载同目录依赖
	if err := s.Store.SaveWorkspace(context.Background(), store.Workspace{ID: store.ComputerID, Name: "此电脑", RootPath: string(filepath.Separator)}); err != nil {
		t.Fatal(err)
	}
	outsideDir := t.TempDir()
	outsideHTML := filepath.Join(outsideDir, "outside.html")
	_ = os.WriteFile(outsideHTML, []byte(`<!doctype html><script src="sibling.js"></script>`), 0o644)
	_ = os.WriteFile(filepath.Join(outsideDir, "sibling.js"), []byte("window.outsideOK=1;"), 0o644)
	rec = adminReq(t, h, "POST", "/admin/p/api/preview/site", map[string]any{"workspaceId": "ws1", "path": outsideHTML})
	if rec.Code != 200 {
		t.Fatalf("工作区外绝对路径预览失败 status=%d body=%s", rec.Code, rec.Body.String())
	}
	var outsideSite previewSiteView
	_ = json.Unmarshal(rec.Body.Bytes(), &outsideSite)
	if outsideSite.Entry != "outside.html" {
		t.Fatalf("工作区外入口异常: %+v", outsideSite)
	}
	if resp, err := http.Get(outsideSite.URL + "sibling.js"); err != nil || resp.StatusCode != 200 {
		t.Fatalf("工作区外同目录依赖不可用: %v %v", err, resp)
	} else {
		_ = resp.Body.Close()
	}

	// 3、站点目录里的软链接不能把工作区外的文件带出来
	_ = os.WriteFile(filepath.Join(wsRoot, "secret.txt"), []byte("do-not-leak"), 0o644)
	_ = os.Symlink(filepath.Join(wsRoot, "secret.txt"), filepath.Join(siteDir, "leak.txt"))
	resp, err := http.Get(site.URL + "leak.txt")
	if err != nil {
		t.Fatalf("GET leak.txt: %v", err)
	}
	_ = resp.Body.Close()
	if resp.StatusCode != http.StatusNotFound {
		t.Fatalf("软链接越界应返回 404，实际 %d", resp.StatusCode)
	}
}

func TestPreviewHTMLBridgeInjectionOnlyWhenRequested(t *testing.T) {
	s := newTestServer(t)
	defer s.StopAllPreviews()
	wsRoot := t.TempDir()
	siteDir := filepath.Join(wsRoot, "docs")
	_ = os.MkdirAll(siteDir, 0o755)
	_ = os.WriteFile(filepath.Join(siteDir, "page.html"), []byte("<!doctype html><html><body><h1>标题</h1><p>正文</p></body></html>"), 0o644)
	_ = os.WriteFile(filepath.Join(siteDir, "app.js"), []byte("console.log(1);"), 0o644)
	if err := s.Store.SaveWorkspace(context.Background(), store.Workspace{ID: "ws1", Name: "w", RootPath: wsRoot}); err != nil {
		t.Fatal(err)
	}
	h := s.AdminHandler()

	// 不带 _pd_bridge=1 时返回原始 HTML，不注入脚本
	rec := adminReq(t, h, "GET", "/admin/p/api/preview/ws/ws1/docs/page.html", nil)
	if rec.Code != 200 || strings.Contains(rec.Body.String(), `data-pd-bridge="1"`) {
		t.Fatalf("不带 _pd_bridge 时不应注入桥接脚本: status=%d body=%s", rec.Code, rec.Body.String())
	}

	// 带 _pd_bridge=1 时注入桥接脚本，且非 HTML 资源不注入
	rec = adminReq(t, h, "GET", "/admin/p/api/preview/ws/ws1/docs/page.html?_pd_bridge=1", nil)
	if rec.Code != 200 || !strings.Contains(rec.Body.String(), `data-pd-bridge="1"`) || !strings.Contains(rec.Body.String(), "pd-web-ready") {
		t.Fatalf("带 _pd_bridge=1 时应注入桥接脚本: status=%d body=%s", rec.Code, rec.Body.String())
	}
	rec = adminReq(t, h, "GET", "/admin/p/api/preview/ws/ws1/docs/app.js?_pd_bridge=1", nil)
	if rec.Code != 200 || strings.Contains(rec.Body.String(), `data-pd-bridge="1"`) {
		t.Fatalf("非 HTML 文件不应注入桥接脚本: status=%d body=%s", rec.Code, rec.Body.String())
	}

	// 独立站点预览同样按 _pd_bridge=1 控制注入
	rec = adminReq(t, h, "POST", "/admin/p/api/preview/site", map[string]any{"workspaceId": "ws1", "path": "docs/page.html"})
	if rec.Code != 200 {
		t.Fatalf("preview site open failed: %d %s", rec.Code, rec.Body.String())
	}
	var site previewSiteView
	if err := json.Unmarshal(rec.Body.Bytes(), &site); err != nil {
		t.Fatal(err)
	}
	resp, err := http.Get(site.URL + site.Entry + "?_pd_bridge=1")
	if err != nil {
		t.Fatalf("GET site bridge: %v", err)
	}
	bodyBytes, _ := io.ReadAll(resp.Body)
	_ = resp.Body.Close()
	if resp.StatusCode != 200 || !strings.Contains(string(bodyBytes), `data-pd-bridge="1"`) {
		t.Fatalf("站点预览带 _pd_bridge=1 应注入桥接脚本: status=%d body=%s", resp.StatusCode, string(bodyBytes))
	}
}
