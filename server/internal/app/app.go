/**
 * 服务组装：按配置创建各模块并启动 HTTPS 监听、本机管理端口、mDNS 广播与定时清理。
 */
package app

import (
	"context"
	"crypto/tls"
	"fmt"
	"log"
	"log/slog"
	"net"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"sync"
	"syscall"
	"time"

	"github.com/ewkzcz/pocketdesk/server/internal/agent"
	"github.com/ewkzcz/pocketdesk/server/internal/ccswitch"
	"github.com/ewkzcz/pocketdesk/server/internal/config"
	"github.com/ewkzcz/pocketdesk/server/internal/control"
	"github.com/ewkzcz/pocketdesk/server/internal/httpapi"
	"github.com/ewkzcz/pocketdesk/server/internal/hub"
	"github.com/ewkzcz/pocketdesk/server/internal/logx"
	"github.com/ewkzcz/pocketdesk/server/internal/netutil"
	"github.com/ewkzcz/pocketdesk/server/internal/notify"
	"github.com/ewkzcz/pocketdesk/server/internal/outbox"
	"github.com/ewkzcz/pocketdesk/server/internal/pairing"
	"github.com/ewkzcz/pocketdesk/server/internal/power"
	"github.com/ewkzcz/pocketdesk/server/internal/security"
	"github.com/ewkzcz/pocketdesk/server/internal/session"
	"github.com/ewkzcz/pocketdesk/server/internal/store"
	"github.com/ewkzcz/pocketdesk/server/internal/terminal"
	"github.com/ewkzcz/pocketdesk/server/internal/tus"
)

/** Options：启动参数 */
type Options struct {
	DataDir    string
	Version    string
	Debug      bool
	Registry   *agent.Registry
	ListenAddr func() []string
	NoMDNS     bool
	Executable string
}

/** App：一个运行中的服务 */
type App struct {
	Opt      Options
	Cfg      *config.Store
	Store    *store.Store
	API      *httpapi.Server
	Sessions *session.Manager
	Terms    *terminal.Manager
	Control  *control.Manager
	Outbox   *outbox.Service
	Tus      *tus.Server
	Identity *security.Identity
	AdminKey string
	logs     *logx.Daily
	power    *power.Keeper
	dispPwr  *power.Keeper
	cancel   context.CancelFunc
	wg       sync.WaitGroup
	servers  []*http.Server
	mdnsMu   sync.Mutex
	mdns     *netutil.Announcer
	mu       sync.Mutex
	quit     chan struct{}
	barMu    sync.Mutex
	barCmd   *exec.Cmd
}

/** DefaultRegistry：各 Agent 的驱动 */
func DefaultRegistry() *agent.Registry {
	return agent.NewRegistry(agent.ClaudeDriver{}, agent.CodexDriver{}, agent.PiDriver{}, agent.ACPDriver{Name: agent.KindDSH}, agent.ACPDriver{Name: agent.KindAGY})
}

/** LoadAdminKey：读取或生成本机管理密钥（0600） */
func LoadAdminKey(dataDir string) (string, error) {
	p := filepath.Join(dataDir, "admin.key")
	if b, err := os.ReadFile(p); err == nil && len(strings.TrimSpace(string(b))) >= 32 {
		return strings.TrimSpace(string(b)), nil
	}
	if err := os.MkdirAll(dataDir, 0o700); err != nil {
		return "", err
	}
	key := security.NewToken()
	if err := os.WriteFile(p, []byte(key), 0o600); err != nil {
		return "", err
	}
	return key, nil
}

/**
 * New：创建全部模块（不监听端口）
 *
 * 处理流程：
 * 1、日志、配置、数据库、证书、管理密钥
 * 2、配对、广播、会话、终端
 * 3、上传、发往手机的队列、防休眠
 * 4、接口层并挂好各模块回调
 */
func New(opt Options) (*App, error) {
	// 1、基础
	if err := os.MkdirAll(opt.DataDir, 0o700); err != nil {
		return nil, err
	}
	logs, err := logx.Setup(filepath.Join(opt.DataDir, "logs"), opt.Debug, os.Stderr)
	if err != nil {
		return nil, err
	}
	cfg, err := config.Open(filepath.Join(opt.DataDir, "config.json"))
	if err != nil {
		return nil, err
	}
	st, err := store.Open(filepath.Join(opt.DataDir, "pocketdesk.db"))
	if err != nil {
		return nil, err
	}
	id, err := security.LoadOrCreateIdentity(filepath.Join(opt.DataDir, "tls"), cfg.Get().HostName)
	if err != nil {
		return nil, err
	}
	key, err := LoadAdminKey(opt.DataDir)
	if err != nil {
		return nil, err
	}
	if opt.Registry == nil {
		opt.Registry = DefaultRegistry()
	}
	if opt.Executable == "" {
		opt.Executable, _ = os.Executable()
	}
	a := &App{Opt: opt, Cfg: cfg, Store: st, Identity: id, AdminKey: key, logs: logs, quit: make(chan struct{})}
	// 2、配对、广播、会话、终端
	h := hub.New()
	pm := pairing.New(st)
	a.Sessions = session.New(session.Deps{
		Store: st, Hub: h, Registry: opt.Registry, Config: cfg.Get,
		Notifier: func() notify.Notifier {
			n := cfg.Get().Notify
			return notify.New(notify.Config{Kind: n.Kind, URL: n.URL, Topic: n.Topic}, nil)
		},
		ToolsCmd: func(sid, cwd string, approve bool) []string {
			cmd := []string{opt.Executable, "mcp", "--data", opt.DataDir, "--session", sid, "--cwd", cwd}
			if approve {
				cmd = append(cmd, "--approve")
			}
			return cmd
		},
		SendCmd:   []string{opt.Executable, "send", "--data", opt.DataDir},
		Providers: ccProviders{},
	})
	a.Terms = terminal.New(terminal.Deps{
		Store: st, Enabled: func() bool { return cfg.Get().Features.Terminal },
		IdleAfter: func() time.Duration { return time.Duration(cfg.Get().TerminalIdleHours) * time.Hour },
		HostName:  func() string { return cfg.Get().HostName },
		OnPreview: func(sid, p string) {
			h.PublishGlobal("session.preview", map[string]string{"session": sid, "preview": p})
		},
	})
	// 3、上传、发往手机的队列、防休眠
	a.Tus, err = tus.New(st, filepath.Join(opt.DataDir, "uploads"), "/files/", httpapi.UploadResolver(cfg, st))
	if err != nil {
		return nil, err
	}
	a.Outbox = outbox.New(st, func() string { return cfg.Get().Transfer.InboxDir })
	a.power = power.New(2 * time.Minute)
	a.dispPwr = power.NewDisplay(90 * time.Second)
	a.Control = control.New(control.Deps{
		Enabled:        func() bool { return cfg.Get().Features.RemoteControl },
		BlockDangerous: func() bool { return cfg.Get().Features.BlockDangerous },
		DisplayPower:   a.dispPwr,
		Audit:          func(dev, act string, detail any) { _ = st.Audit(context.Background(), dev, act, detail) },
		OnState: func(cst control.ControlState) {
			h.PublishGlobal("control.state", cst)
			a.syncControlBar(cst.Active)
		},
	})
	// 4、接口层
	a.API = &httpapi.Server{
		Cfg: cfg, Store: st, Identity: id, Pairing: pm, Sessions: a.Sessions, Terms: a.Terms, Control: a.Control, Hub: h,
		Tus: a.Tus, Outbox: a.Outbox, Power: a.power, Version: opt.Version, DataDir: opt.DataDir,
		AdminKey: key, LogDir: filepath.Join(opt.DataDir, "logs"), Quit: a.Quit,
	}
	a.Tus.DeviceOf = httpapi.DeviceID
	a.Tus.OnComplete = a.API.OnUploadComplete
	a.Tus.OnProgress = a.API.OnUploadProgress
	a.Outbox.OnNew = a.API.OnOutboxNew
	return a, nil
}

/**
 * syncControlBar：控制开始时拉起独立置顶浮条进程，控制结束后关掉
 *
 * 处理流程：
 * 1、仅 macOS 有独立浮条实现，其他系统沿用页面内的控制横幅
 * 2、已有浮条进程时复用，避免重复窗口
 */
func (a *App) syncControlBar(active bool) {
	if runtime.GOOS != "darwin" {
		return
	}
	a.barMu.Lock()
	defer a.barMu.Unlock()
	if active {
		if a.barCmd != nil {
			return
		}
		exe, err := os.Executable()
		if err != nil {
			return
		}
		cmd := exec.Command(exe, "ctlbar", "--data", a.Opt.DataDir)
		if err := cmd.Start(); err != nil {
			return
		}
		a.barCmd = cmd
		go func() {
			_ = cmd.Wait()
			a.barMu.Lock()
			if a.barCmd == cmd {
				a.barCmd = nil
			}
			a.barMu.Unlock()
		}()
		return
	}
	if a.barCmd != nil && a.barCmd.Process != nil {
		_ = a.barCmd.Process.Signal(syscall.SIGTERM)
		a.barCmd = nil
	}
}

/** TLSConfig：只用 HTTP/1.1，保证每一路传输是独立的 TCP 连接 */
func (a *App) TLSConfig() *tls.Config {
	return &tls.Config{Certificates: []tls.Certificate{a.Identity.Cert}, MinVersion: tls.VersionTLS12, NextProtos: []string{"http/1.1"}}
}

/**
 * Start：启动后台任务与监听
 *
 * 处理流程：
 * 1、恢复遗留状态，确保文件传输助手存在，首次运行时登记默认工作区
 * 2、启动定时清理
 * 3、手机端 HTTPS 按地址监听，管理端口只监听回环
 * 4、局域网广播 mDNS
 */
func (a *App) Start(ctx context.Context) error {
	ctx, a.cancel = context.WithCancel(ctx)
	// 1、恢复
	agent.CleanTemp()
	a.Sessions.Recover(ctx)
	a.Terms.MarkStale(ctx)
	if err := a.API.EnsureAssistant(ctx); err != nil {
		return err
	}
	a.defaultWorkspace(ctx)
	// 2、后台任务
	a.wg.Add(1)
	go a.maintenance(ctx)
	a.wg.Add(1)
	go func() {
		defer a.wg.Done()
		a.API.AssistantSyncLoop(ctx)
	}()
	// 3、监听
	cfg := a.Cfg.Get()
	phone := &http.Server{Handler: a.API.Handler(), TLSConfig: a.TLSConfig(), ReadHeaderTimeout: 20 * time.Second, TLSNextProto: map[string]func(*http.Server, *tls.Conn, http.Handler){}, ErrorLog: quietLog()}
	admin := &http.Server{Handler: a.API.AdminHandler(), ReadHeaderTimeout: 20 * time.Second}
	a.servers = []*http.Server{phone, admin}
	list := a.Opt.ListenAddr
	if list == nil {
		list = netutil.DefaultAddrs
	}
	ls := netutil.NewListenerSet(cfg.Port, list, func(ln net.Listener) {
		phone.Serve(tls.NewListener(ln, phone.TLSConfig))
	})
	if !a.Opt.NoMDNS {
		ls.OnChange = a.refreshMDNS
	}
	a.wg.Add(1)
	go func() {
		defer a.wg.Done()
		ls.Run(ctx)
	}()
	aln, err := net.Listen("tcp", netutil.HostPort("127.0.0.1", cfg.AdminPort))
	if err != nil {
		return fmt.Errorf("本机管理端口 %d 被占用: %w", cfg.AdminPort, err)
	}
	go admin.Serve(aln)
	// 4、广播
	if !a.Opt.NoMDNS {
		a.refreshMDNS()
	}
	return nil
}

/** refreshMDNS：网卡或局域网 IP 变化后重建 mDNS 广播，确保手机在切换 Wi-Fi/热点后仍能发现新地址 */
func (a *App) refreshMDNS() {
	if a.Opt.NoMDNS {
		return
	}
	cfg := a.Cfg.Get()
	a.mdnsMu.Lock()
	defer a.mdnsMu.Unlock()
	if a.mdns != nil {
		a.mdns.Close()
		a.mdns = nil
	}
	if m, err := netutil.Announce(cfg.HostName, cfg.Port, a.Identity.Fingerprint); err == nil {
		a.mdns = m
	} else {
		slog.Warn("mDNS 广播失败", "err", err)
	}
}

/** defaultWorkspace：创建默认工作目录并登记为工作区 */
func (a *App) defaultWorkspace(ctx context.Context) {
	p := a.Cfg.Get().DefaultWorkspace
	if err := os.MkdirAll(p, 0o755); err != nil {
		slog.Warn("创建默认工作目录失败", "err", err)
		return
	}
	if _, err := a.Store.EnsureDefault(ctx, p, security.NewID()[:12]); err != nil {
		slog.Warn("登记默认工作目录失败", "err", err)
	}
}

/** maintenance：每天归档旧事件、清理过期审计与 7 天未完成的上传 */
func (a *App) maintenance(ctx context.Context) {
	defer a.wg.Done()
	run := func() {
		if n, err := a.Store.Maintain(ctx, filepath.Join(a.Opt.DataDir, "archive"), store.DefaultRetention); err != nil {
			slog.Warn("归档事件失败", "err", err)
		} else if n > 0 {
			slog.Info("已归档事件", "count", n)
		}
		days := a.Cfg.Get().Transfer.UploadExpireDays
		if _, err := a.Tus.Expire(ctx, time.Duration(days)*24*time.Hour); err != nil {
			slog.Warn("清理过期上传失败", "err", err)
		}
	}
	run()
	t := time.NewTicker(24 * time.Hour)
	defer t.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-t.C:
			run()
		}
	}
}

/** Quit：请求退出 */
func (a *App) Quit() {
	a.mu.Lock()
	defer a.mu.Unlock()
	select {
	case <-a.quit:
	default:
		close(a.quit)
	}
}

/** Done：收到退出请求 */
func (a *App) Done() <-chan struct{} { return a.quit }

/** Close：停止监听并释放资源 */
func (a *App) Close() error {
	if a.cancel != nil {
		a.cancel()
	}
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	for _, s := range a.servers {
		s.Shutdown(ctx)
	}
	a.mdnsMu.Lock()
	a.mdns.Close()
	a.mdns = nil
	a.mdnsMu.Unlock()
	a.Sessions.Shutdown()
	a.Terms.Shutdown()
	if a.API != nil {
		a.API.StopAllPreviews()
	}
	if a.Control != nil {
		a.Control.Close()
	}
	a.syncControlBar(false)
	a.power.Close()
	if a.dispPwr != nil {
		a.dispPwr.Close()
	}
	a.wg.Wait()
	err := a.Store.Close()
	a.logs.Close()
	return err
}

/** debugWriter：把 http.Server 的内部错误（如 TLS 握手失败）降为调试日志，避免刷屏 */
type debugWriter struct{}

/** Write：写入调试日志 */
func (debugWriter) Write(p []byte) (int, error) {
	slog.Debug("http", "msg", strings.TrimSpace(string(p)))
	return len(p), nil
}

/** quietLog：http.Server 使用的日志 */
func quietLog() *log.Logger { return log.New(debugWriter{}, "", 0) }

/** ccProviders：会话的模型供应商取自 CC Switch */
type ccProviders struct{}

/** Launch：按供应商 ID 生成启动参数 */
func (ccProviders) Launch(ctx context.Context, kind, id string) (session.ProviderLaunch, error) {
	p, err := ccswitch.Get(ctx, kind, id)
	if err != nil {
		return session.ProviderLaunch{}, err
	}
	l, err := ccswitch.LaunchFor(kind, p)
	if err != nil {
		return session.ProviderLaunch{}, err
	}
	return session.ProviderLaunch{Name: p.Name, Settings: l.Settings, Config: l.Config, Env: l.Env, Model: l.Model}, nil
}
