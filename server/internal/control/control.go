/**
 * 电脑远程控制核心：管理控制锁、按键防卡死、防熄屏租约、物理操作退让、高危快捷键过滤与安全审计。
 */
package control

import (
	"errors"
	"fmt"
	"strings"
	"sync"
	"time"

	"github.com/ewkzcz/pocketdesk/server/internal/power"
)

var (
	ErrDisabled         = errors.New("电脑端未开启远程控制功能")
	ErrUnsupported      = errors.New("这台电脑暂不支持当前控制操作")
	ErrLockedByOther    = errors.New("另一台设备正在控制电脑，请稍后再试")
	ErrNotHolder        = errors.New("当前未持有控制权")
	ErrDangerousBlocked = errors.New("已拦截高危系统快捷键")
	ErrRateLimited      = errors.New("操作过于频繁，请稍后重试")
	ErrPhysicalOverride = errors.New("检测到本机鼠标正在操作，已临时让出控制")
	ErrScreenLocked     = errors.New("电脑处于锁屏状态，请先在电脑上解锁")
	ErrSecureInput      = errors.New("电脑处于密码安全输入状态，系统禁止模拟按键")
	ErrNoPermission     = errors.New("电脑端没有辅助功能权限，请在电脑上打开「隐私与安全性 → 辅助功能」后重试")
	ErrUIPIBlocked      = errors.New("目标窗口权限高于当前程序（UIPI 受限）")
)

/** Capabilities：当前电脑支持的控制能力与系统安全状态 */
type Capabilities struct {
	Platform             string `json:"platform"`
	Supported            bool   `json:"supported"`
	Mouse                bool   `json:"mouse"`
	Keyboard             bool   `json:"keyboard"`
	Window               bool   `json:"window"`
	Screen               bool   `json:"screen"`
	AccessibilityGranted bool   `json:"accessibilityGranted"`
	ScreenGranted        bool   `json:"screenGranted"`
	SecureInput          bool   `json:"secureInput"`
	ScreenLocked         bool   `json:"screenLocked"`
	UIPIBlocked          bool   `json:"uipiBlocked"`
}

/** Display：显示器逻辑坐标与缩放信息 */
type Display struct {
	ID      string  `json:"id"`
	Name    string  `json:"name"`
	X       int     `json:"x"`
	Y       int     `json:"y"`
	Width   int     `json:"width"`
	Height  int     `json:"height"`
	Scale   float64 `json:"scale"`
	Primary bool    `json:"primary"`
}

/** WindowInfo：电脑上可见的窗口条目 */
type WindowInfo struct {
	ID          string `json:"id"`
	PID         int    `json:"pid"`
	App         string `json:"app"`
	Title       string `json:"title"`
	X           int    `json:"x"`
	Y           int    `json:"y"`
	Width       int    `json:"width"`
	Height      int    `json:"height"`
	Active      bool   `json:"active"`
	Minimized   bool   `json:"minimized"`
	UIPIBlocked bool   `json:"uipiBlocked"`
	DisplayID   string `json:"displayId"`
}

/** ScreenFrame：压缩后的屏幕快照 */
type ScreenFrame struct {
	DisplayID   string `json:"displayId"`
	Width       int    `json:"width"`
	Height      int    `json:"height"`
	ImageWidth  int    `json:"imageWidth"`
	ImageHeight int    `json:"imageHeight"`
	Format      string `json:"format"`
	Data        []byte `json:"-"`
}

/** ControlState：供手机端与桌面端展示的控制状态 */
type ControlState struct {
	Enabled         bool         `json:"enabled"`
	BlockDangerous  bool         `json:"blockDangerous"`
	Active          bool         `json:"active"`
	HolderDeviceID  string       `json:"holderDeviceId"`
	HolderName      string       `json:"holderName"`
	DisplayAwake    bool         `json:"displayAwake"`
	OverridePaused  bool         `json:"overridePaused"`
	ActiveDisplayID string       `json:"activeDisplayId"`
	Displays        []Display    `json:"displays"`
	Capabilities    Capabilities `json:"capabilities"`
}

/** Command：从控制通道收到的单条输入指令 */
type Command struct {
	Type      string   `json:"type"`
	Button    string   `json:"button,omitempty"`
	DX        float64  `json:"dx,omitempty"`
	DY        float64  `json:"dy,omitempty"`
	NX        float64  `json:"nx,omitempty"`
	NY        float64  `json:"ny,omitempty"`
	DisplayID string   `json:"displayId,omitempty"`
	Key       string   `json:"key,omitempty"`
	Mods      []string `json:"mods,omitempty"`
	Text      string   `json:"text,omitempty"`
	WindowID  string   `json:"windowId,omitempty"`
}

/** Driver：各操作系统原生控制能力接口 */
type Driver interface {
	Capabilities() Capabilities
	Displays() ([]Display, error)
	CursorPos() (int, int, error)
	MoveMouse(x, y int) error
	MouseButton(button string, down bool) error
	Scroll(dx, dy int) error
	KeyEvent(key string, down bool, mods []string) error
	ClearModifiers() error
	TypeUnicode(text string) error
	PasteText(text string) error
	SetClipboardFiles(paths []string) error
	Windows() ([]WindowInfo, error)
	FocusWindow(id string) error
	CaptureDisplay(displayID string, maxEdge int, quality int) (*ScreenFrame, error)
	RequestPermissions(kind string) error
}

/** Deps：管理器依赖 */
type Deps struct {
	Driver         Driver
	Enabled        func() bool
	BlockDangerous func() bool
	DisplayPower   *power.Keeper
	Audit          func(deviceID, action string, detail any)
	OnState        func(ControlState)
	LeaseTimeout   time.Duration
	IdleTimeout    time.Duration
}

/**
 * Manager：协调远程控制锁、速率限制、物理退让、防卡键清理与防熄屏租约
 */
type Manager struct {
	drv            Driver
	enabled        func() bool
	blockDangerous func() bool
	displayPower   *power.Keeper
	audit          func(deviceID, action string, detail any)
	onState        func(ControlState)
	leaseTimeout   time.Duration
	idleTimeout    time.Duration
	now            func() time.Time

	mu              sync.Mutex
	holderID        string
	holderName      string
	activeDisplayID string
	lastWindowID    string
	cycleOrder      []string
	pressed         map[string]struct{}
	pressedButtons  map[string]struct{}
	lastActivity    time.Time
	lastInjectedX   int
	lastInjectedY   int
	lastInjectedAt  time.Time
	overrideUntil   time.Time
	rateWindow      time.Time
	rateMoves       int
	rateActions     int
	watchdog        *time.Timer
	closed          bool
}

/** New：创建控制管理器 */
func New(d Deps) *Manager {
	drv := d.Driver
	if drv == nil {
		drv = newDriver()
	}
	lease := d.LeaseTimeout
	if lease <= 0 {
		lease = 90 * time.Second
	}
	idle := d.IdleTimeout
	if idle <= 0 {
		idle = 4 * time.Second
	}
	m := &Manager{
		drv:            drv,
		enabled:        d.Enabled,
		blockDangerous: d.BlockDangerous,
		displayPower:   d.DisplayPower,
		audit:          d.Audit,
		onState:        d.OnState,
		leaseTimeout:   lease,
		idleTimeout:    idle,
		now:            time.Now,
		pressed:        make(map[string]struct{}),
	}
	if m.enabled == nil {
		m.enabled = func() bool { return false }
	}
	if m.blockDangerous == nil {
		m.blockDangerous = func() bool { return true }
	}
	return m
}

/** State：返回当前控制与安全状态快照 */
func (m *Manager) State() ControlState {
	caps := m.drv.Capabilities()
	displays, _ := m.drv.Displays()
	m.mu.Lock()
	activeDisp := m.activeDisplayID
	if activeDisp == "" && len(displays) > 0 {
		activeDisp = displays[0].ID
		for _, d := range displays {
			if d.Primary {
				activeDisp = d.ID
				break
			}
		}
	}
	st := ControlState{
		Enabled:         m.enabled(),
		BlockDangerous:  m.blockDangerous(),
		Active:          m.holderID != "",
		HolderDeviceID:  m.holderID,
		HolderName:      m.holderName,
		DisplayAwake:    m.displayPower != nil && m.displayPower.Holding(),
		OverridePaused:  m.now().Before(m.overrideUntil),
		ActiveDisplayID: activeDisp,
		Displays:        displays,
		Capabilities:    caps,
	}
	m.mu.Unlock()
	return st
}

/**
 * Acquire：申请或续期独占控制权，同时激活防熄屏租约
 *
 * 处理流程：
 * 1、确认远控总开关已开、系统未锁屏
 * 2、同一设备续期；其余设备仅在上一持有者租约已过期时允许接管
 * 3、刷新不熄屏租约与超时监控
 */
func (m *Manager) Acquire(deviceID, deviceName string) (ControlState, error) {
	if !m.enabled() {
		return m.State(), ErrDisabled
	}
	caps := m.drv.Capabilities()
	if !caps.Supported {
		return m.State(), ErrUnsupported
	}
	if caps.ScreenLocked {
		return m.State(), ErrScreenLocked
	}
	now := m.now()
	var changed bool
	m.mu.Lock()
	if m.holderID != "" && m.holderID != deviceID && now.Sub(m.lastActivity) < m.leaseTimeout {
		m.mu.Unlock()
		return m.State(), ErrLockedByOther
	}
	if m.holderID != deviceID {
		if m.holderID != "" {
			m.releasePressedLocked()
		}
		m.holderID = deviceID
		m.holderName = deviceName
		changed = true
	}
	m.lastActivity = now
	m.overrideUntil = time.Time{}
	if x, y, err := m.drv.CursorPos(); err == nil {
		m.lastInjectedX, m.lastInjectedY = x, y
		m.lastInjectedAt = time.Time{}
	}
	m.resetWatchdogLocked()
	m.mu.Unlock()

	if m.displayPower != nil {
		m.displayPower.Touch()
	}
	if changed {
		go m.warmCycleOrder()
	}
	if changed && m.audit != nil {
		m.audit(deviceID, "control.lock", map[string]string{"name": deviceName})
	}
	st := m.State()
	if changed {
		m.emitState(st)
	}
	return st, nil
}

/** Release：释放控制权、松开全部按键并解除防熄屏 */
func (m *Manager) Release(deviceID, reason string) ControlState {
	m.mu.Lock()
	if m.holderID == "" || (deviceID != "" && m.holderID != deviceID) {
		m.mu.Unlock()
		return m.State()
	}
	prev := m.holderID
	m.holderID = ""
	m.holderName = ""
	m.lastInjectedAt = time.Time{}
	m.overrideUntil = time.Time{}
	if m.watchdog != nil {
		m.watchdog.Stop()
		m.watchdog = nil
	}
	m.releasePressedLocked()
	m.mu.Unlock()

	if m.displayPower != nil {
		m.displayPower.Close()
	}
	if m.audit != nil {
		m.audit(prev, "control.unlock", map[string]string{"reason": reason})
	}
	st := m.State()
	m.emitState(st)
	return st
}

/** Revoke：桌面端急停，立刻切断所有手机控制并松开全部按键 */
func (m *Manager) Revoke() ControlState {
	return m.Release("", "kill_switch")
}

/** SetDisplay：切换当前主控显示器 */
func (m *Manager) SetDisplay(deviceID, displayID string) error {
	if err := m.ensureHolder(deviceID); err != nil {
		return err
	}
	displays, err := m.drv.Displays()
	if err != nil {
		return err
	}
	for _, d := range displays {
		if d.ID == displayID {
			m.mu.Lock()
			m.activeDisplayID = displayID
			m.lastActivity = m.now()
			m.mu.Unlock()
			m.emitState(m.State())
			return nil
		}
	}
	return fmt.Errorf("未找到显示器：%s", displayID)
}

/** Windows：获取当前可见窗口列表 */
func (m *Manager) Windows() ([]WindowInfo, error) {
	if !m.enabled() {
		return nil, ErrDisabled
	}
	return m.drv.Windows()
}

/** FocusWindow：激活并置顶指定窗口，手动选窗后重新开始一轮切窗顺序 */
func (m *Manager) FocusWindow(deviceID, windowID string) error {
	m.mu.Lock()
	m.cycleOrder = nil
	m.mu.Unlock()
	return m.focus(deviceID, windowID)
}

/** focus：真正聚焦窗口，记录当前窗口供上/下一个窗口使用 */
func (m *Manager) focus(deviceID, windowID string) error {
	if !m.enabled() {
		return ErrDisabled
	}
	caps := m.drv.Capabilities()
	if caps.ScreenLocked {
		return ErrScreenLocked
	}
	if caps.Platform == "darwin" && !caps.AccessibilityGranted {
		return ErrNoPermission
	}
	if m.displayPower != nil {
		m.displayPower.Touch()
	}
	if err := m.drv.FocusWindow(windowID); err != nil {
		return err
	}
	m.mu.Lock()
	m.lastWindowID = windowID
	m.mu.Unlock()
	if m.audit != nil {
		m.audit(deviceID, "control.focus", map[string]string{"windowId": windowID})
	}
	return nil
}

/** CycleWindow：切到相邻的可见窗口，dir 为 1 下一个、-1 上一个 */
func (m *Manager) CycleWindow(deviceID string, dir int) error {
	if !m.enabled() {
		return ErrDisabled
	}
	if m.displayPower != nil {
		m.displayPower.Touch()
	}
	// 一轮切换沿用第一次枚举的顺序：直接按缓存顺序切，快且不会来回跳
	m.mu.Lock()
	order := m.cycleOrder
	last := m.lastWindowID
	m.mu.Unlock()
	if len(order) > 0 {
		if idx := indexOfID(order, last); idx >= 0 {
			next := ((idx+dir)%len(order) + len(order)) % len(order)
			if err := m.focus(deviceID, order[next]); err == nil {
				return nil
			}
			m.mu.Lock()
			m.cycleOrder = nil
			m.mu.Unlock()
		}
	}
	wins, err := m.drv.Windows()
	if err != nil {
		return err
	}
	if len(wins) == 0 {
		return errors.New("没有可切换的窗口")
	}
	order = make([]string, len(wins))
	for i, w := range wins {
		order[i] = w.ID
	}
	idx := indexOfID(order, last)
	if idx < 0 {
		for _, w := range wins {
			if w.Active {
				idx = indexOfID(order, w.ID)
				break
			}
		}
	}
	if idx < 0 {
		idx = 0
	}
	next := ((idx+dir)%len(order) + len(order)) % len(order)
	m.mu.Lock()
	m.cycleOrder = order
	m.mu.Unlock()
	return m.focus(deviceID, order[next])
}

/** CaptureScreen：截取目标显示器压缩图像 */
func (m *Manager) CaptureScreen(displayID string, maxEdge, quality int) (*ScreenFrame, error) {
	if !m.enabled() {
		return nil, ErrDisabled
	}
	caps := m.drv.Capabilities()
	if caps.ScreenLocked {
		return nil, ErrScreenLocked
	}
	if displayID == "" {
		m.mu.Lock()
		displayID = m.activeDisplayID
		m.mu.Unlock()
	}
	return m.drv.CaptureDisplay(displayID, maxEdge, quality)
}

/** RequestPermissions：主动触发本机系统权限弹窗（仅支持桌面端触发） */
func (m *Manager) RequestPermissions(kind string) error {
	return m.drv.RequestPermissions(kind)
}

/** HandleHeartbeat：续期活跃控制通道，保持不熄屏并复位超时监控 */
func (m *Manager) HandleHeartbeat(deviceID string) error {
	if err := m.ensureHolder(deviceID); err != nil {
		return err
	}
	m.mu.Lock()
	m.lastActivity = m.now()
	m.resetWatchdogLocked()
	m.mu.Unlock()
	if m.displayPower != nil {
		m.displayPower.Touch()
	}
	return nil
}

/**
 * Execute：执行来自手机端的一条鼠标、键盘、文本或切窗指令
 *
 * 处理流程：
 * 1、校验开关、控制锁持有者与速率限制
 * 2、校验锁屏/辅助功能权限，并检测是否因物理鼠标操作处于让出期
 * 3、分发并追踪已按下键状态，记录脱敏审计
 */
func (m *Manager) Execute(deviceID string, cmd Command) error {
	if !m.enabled() {
		return ErrDisabled
	}
	if err := m.ensureHolder(deviceID); err != nil {
		return err
	}
	if cmd.Type == "heartbeat" {
		return m.HandleHeartbeat(deviceID)
	}
	if cmd.Type == "release_all" {
		m.mu.Lock()
		m.releasePressedLocked()
		m.lastActivity = m.now()
		m.mu.Unlock()
		return nil
	}
	isMove := cmd.Type == "move_rel" || cmd.Type == "move_abs"
	if err := m.checkRate(isMove); err != nil {
		return err
	}
	caps := m.drv.Capabilities()
	if caps.ScreenLocked {
		return ErrScreenLocked
	}
	if caps.Platform == "darwin" && !caps.AccessibilityGranted {
		return ErrNoPermission
	}
	if m.checkPhysicalOverride() {
		return ErrPhysicalOverride
	}

	m.mu.Lock()
	m.lastActivity = m.now()
	m.resetWatchdogLocked()
	m.mu.Unlock()
	if m.displayPower != nil {
		m.displayPower.Touch()
	}

	switch cmd.Type {
	case "move_rel":
		return m.moveRelative(cmd.DX, cmd.DY)
	case "move_abs":
		return m.moveAbsolute(cmd.DisplayID, cmd.NX, cmd.NY)
	case "mouse_down":
		return m.setMouseButton(deviceID, cmd.Button, true)
	case "mouse_up":
		return m.setMouseButton(deviceID, cmd.Button, false)
	case "click":
		if err := m.drv.MouseButton(cmd.Button, true); err != nil {
			return err
		}
		return m.drv.MouseButton(cmd.Button, false)
	case "dblclick":
		for range 2 {
			if err := m.drv.MouseButton(cmd.Button, true); err != nil {
				return err
			}
			if err := m.drv.MouseButton(cmd.Button, false); err != nil {
				return err
			}
		}
		return nil
	case "scroll":
		return m.drv.Scroll(int(cmd.DX), int(cmd.DY))
	case "key_down":
		if caps.SecureInput {
			return ErrSecureInput
		}
		k := normKey(cmd.Key)
		if k == "" {
			return nil
		}
		m.trackKey(k, true)
		return m.drv.KeyEvent(k, true, cmd.Mods)
	case "key_up":
		k := normKey(cmd.Key)
		if k == "" {
			return nil
		}
		m.trackKey(k, false)
		return m.drv.KeyEvent(k, false, cmd.Mods)
	case "key_tap":
		if caps.SecureInput {
			return ErrSecureInput
		}
		return m.tapKey(cmd.Key, cmd.Mods)
	case "shortcut":
		if caps.SecureInput {
			return ErrSecureInput
		}
		if m.blockDangerous() && IsDangerousShortcut(caps.Platform, cmd.Mods, cmd.Key) {
			return ErrDangerousBlocked
		}
		if err := m.tapKey(cmd.Key, cmd.Mods); err != nil {
			return err
		}
		if m.audit != nil {
			m.audit(deviceID, "control.shortcut", map[string]any{"mods": cmd.Mods, "key": normKey(cmd.Key)})
		}
		return nil
	case "text":
		if caps.SecureInput {
			return ErrSecureInput
		}
		if cmd.Text == "" {
			return nil
		}
		if err := m.drv.TypeUnicode(cmd.Text); err != nil {
			return err
		}
		if m.audit != nil {
			m.audit(deviceID, "control.text", map[string]int{"len": len([]rune(cmd.Text))})
		}
		return nil
	case "paste":
		if caps.SecureInput {
			return ErrSecureInput
		}
		if cmd.Text == "" {
			return nil
		}
		if err := m.drv.PasteText(cmd.Text); err != nil {
			return err
		}
		if m.audit != nil {
			m.audit(deviceID, "control.paste", map[string]int{"len": len([]rune(cmd.Text))})
		}
		return nil
	case "focus_window":
		return m.FocusWindow(deviceID, cmd.WindowID)
	case "next_window":
		return m.CycleWindow(deviceID, 1)
	case "prev_window":
		return m.CycleWindow(deviceID, -1)
	case "set_display":
		return m.SetDisplay(deviceID, cmd.DisplayID)
	default:
		return fmt.Errorf("未知控制指令：%s", cmd.Type)
	}
}

/** PasteFiles：把上传到受控电脑的文件放入系统剪贴板并粘贴到当前窗口 */
func (m *Manager) PasteFiles(deviceID string, paths []string) error {
	if !m.enabled() {
		return ErrDisabled
	}
	if err := m.ensureHolder(deviceID); err != nil {
		return err
	}
	if len(paths) == 0 {
		return nil
	}
	caps := m.drv.Capabilities()
	if caps.ScreenLocked {
		return ErrScreenLocked
	}
	if caps.Platform == "darwin" && !caps.AccessibilityGranted {
		return ErrNoPermission
	}
	if caps.SecureInput {
		return ErrSecureInput
	}
	if m.checkPhysicalOverride() {
		return ErrPhysicalOverride
	}
	m.mu.Lock()
	m.lastActivity = m.now()
	m.resetWatchdogLocked()
	m.mu.Unlock()
	if m.displayPower != nil {
		m.displayPower.Touch()
	}
	if err := m.drv.SetClipboardFiles(paths); err != nil {
		return err
	}
	mod := "ctrl"
	if caps.Platform == "darwin" {
		mod = "cmd"
	}
	if err := m.tapKey("v", []string{mod}); err != nil {
		return err
	}
	if m.audit != nil {
		m.audit(deviceID, "control.paste_files", map[string]int{"count": len(paths)})
	}
	return nil
}

/** Close：关闭时确保释放全部按键与熄屏断言 */
func (m *Manager) Close() {
	m.mu.Lock()
	m.closed = true
	if m.watchdog != nil {
		m.watchdog.Stop()
		m.watchdog = nil
	}
	m.holderID = ""
	m.holderName = ""
	m.releasePressedLocked()
	m.mu.Unlock()
	if m.displayPower != nil {
		m.displayPower.Close()
	}
}

/** IsDangerousShortcut：识别可能导致远程失联的系统级高危快捷键 */
func IsDangerousShortcut(platform string, mods []string, key string) bool {
	k := normKey(key)
	hasCtrl, hasAlt, hasShift, hasCmd := false, false, false, false
	for _, mod := range mods {
		switch normKey(mod) {
		case "ctrl":
			hasCtrl = true
		case "alt":
			hasAlt = true
		case "shift":
			hasShift = true
		case "cmd", "meta":
			hasCmd = true
		}
	}
	if hasCtrl && hasAlt && (k == "delete" || k == "del") {
		return true
	}
	if platform == "darwin" {
		// Cmd+Ctrl+Q 锁屏、Cmd+Opt+Esc 强制退出、Cmd+Opt+Power 睡眠
		if hasCmd && hasCtrl && k == "q" {
			return true
		}
		if hasCmd && hasAlt && k == "esc" {
			return true
		}
		if hasCmd && hasShift && k == "q" {
			return true
		}
	}
	if platform == "windows" {
		// Win+L 锁屏
		if hasCmd && k == "l" {
			return true
		}
	}
	return false
}

func (m *Manager) ensureHolder(deviceID string) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.holderID == "" || m.holderID != deviceID {
		return ErrNotHolder
	}
	return nil
}

func (m *Manager) checkRate(isMove bool) error {
	now := m.now()
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.rateWindow.IsZero() || now.Sub(m.rateWindow) >= time.Second {
		m.rateWindow = now
		m.rateMoves = 0
		m.rateActions = 0
	}
	if isMove {
		m.rateMoves++
		if m.rateMoves > 240 {
			return ErrRateLimited
		}
		return nil
	}
	m.rateActions++
	if m.rateActions > 60 {
		return ErrRateLimited
	}
	return nil
}

func (m *Manager) checkPhysicalOverride() bool {
	now := m.now()
	m.mu.Lock()
	if now.Before(m.overrideUntil) {
		m.mu.Unlock()
		return true
	}
	lastAt := m.lastInjectedAt
	lastX, lastY := m.lastInjectedX, m.lastInjectedY
	m.mu.Unlock()

	if lastAt.IsZero() || now.Sub(lastAt) < 120*time.Millisecond {
		return false
	}
	curX, curY, err := m.drv.CursorPos()
	if err != nil {
		return false
	}
	dx := curX - lastX
	dy := curY - lastY
	if dx*dx+dy*dy > 120*120 {
		m.mu.Lock()
		m.overrideUntil = now.Add(3 * time.Second)
		m.lastInjectedX, m.lastInjectedY = curX, curY
		m.lastInjectedAt = time.Time{}
		m.releasePressedLocked()
		m.mu.Unlock()
		m.emitState(m.State())
		return true
	}
	return false
}

func (m *Manager) moveRelative(dx, dy float64) error {
	curX, curY, err := m.drv.CursorPos()
	if err != nil {
		return err
	}
	displays, _ := m.drv.Displays()
	nx := curX + int(dx)
	ny := curY + int(dy)
	if len(displays) > 0 {
		minX, minY, maxX, maxY := displays[0].X, displays[0].Y, displays[0].X+displays[0].Width-1, displays[0].Y+displays[0].Height-1
		for _, d := range displays[1:] {
			if d.X < minX {
				minX = d.X
			}
			if d.Y < minY {
				minY = d.Y
			}
			if d.X+d.Width-1 > maxX {
				maxX = d.X + d.Width - 1
			}
			if d.Y+d.Height-1 > maxY {
				maxY = d.Y + d.Height - 1
			}
		}
		if nx < minX {
			nx = minX
		} else if nx > maxX {
			nx = maxX
		}
		if ny < minY {
			ny = minY
		} else if ny > maxY {
			ny = maxY
		}
	}
	return m.applyMove(nx, ny)
}

func (m *Manager) moveAbsolute(displayID string, nx, ny float64) error {
	displays, err := m.drv.Displays()
	if err != nil || len(displays) == 0 {
		return ErrUnsupported
	}
	if displayID == "" {
		m.mu.Lock()
		displayID = m.activeDisplayID
		m.mu.Unlock()
	}
	target := displays[0]
	for _, d := range displays {
		if (displayID != "" && d.ID == displayID) || (displayID == "" && d.Primary) {
			target = d
			break
		}
	}
	if nx < 0 {
		nx = 0
	} else if nx > 1 {
		nx = 1
	}
	if ny < 0 {
		ny = 0
	} else if ny > 1 {
		ny = 1
	}
	x := target.X + int(nx*float64(max(1, target.Width-1)))
	y := target.Y + int(ny*float64(max(1, target.Height-1)))
	return m.applyMove(x, y)
}

func (m *Manager) applyMove(x, y int) error {
	if err := m.drv.MoveMouse(x, y); err != nil {
		return err
	}
	m.mu.Lock()
	m.lastInjectedX = x
	m.lastInjectedY = y
	m.lastInjectedAt = m.now()
	m.mu.Unlock()
	return nil
}

func (m *Manager) tapKey(key string, mods []string) error {
	k := normKey(key)
	if k == "" {
		return nil
	}
	normMods := make([]string, 0, len(mods))
	for _, mod := range mods {
		if nm := normKey(mod); nm != "" {
			normMods = append(normMods, nm)
		}
	}
	for _, mod := range normMods {
		m.trackKey(mod, true)
		_ = m.drv.KeyEvent(mod, true, nil)
	}
	m.trackKey(k, true)
	err := m.drv.KeyEvent(k, true, normMods)
	if errUp := m.drv.KeyEvent(k, false, normMods); err == nil {
		err = errUp
	}
	m.trackKey(k, false)
	for i := len(normMods) - 1; i >= 0; i-- {
		_ = m.drv.KeyEvent(normMods[i], false, nil)
		m.trackKey(normMods[i], false)
	}
	_ = m.drv.ClearModifiers()
	return err
}

func (m *Manager) trackKey(k string, down bool) {
	m.mu.Lock()
	defer m.mu.Unlock()
	if down {
		m.pressed[k] = struct{}{}
	} else {
		delete(m.pressed, k)
	}
}

func (m *Manager) setMouseButton(deviceID, button string, down bool) error {
	button = strings.ToLower(button)
	if button != "right" && button != "middle" {
		button = "left"
	}
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.holderID != deviceID {
		return ErrNotHolder
	}
	if err := m.drv.MouseButton(button, down); err != nil {
		return err
	}
	if down {
		if m.pressedButtons == nil {
			m.pressedButtons = make(map[string]struct{})
		}
		m.pressedButtons[button] = struct{}{}
	} else {
		delete(m.pressedButtons, button)
	}
	return nil
}

func (m *Manager) releasePressedLocked() {
	for k := range m.pressed {
		_ = m.drv.KeyEvent(k, false, nil)
		delete(m.pressed, k)
	}
	for button := range m.pressedButtons {
		_ = m.drv.MouseButton(button, false)
		delete(m.pressedButtons, button)
	}
	_ = m.drv.ClearModifiers()
}

func (m *Manager) resetWatchdogLocked() {
	if m.closed {
		return
	}
	if m.watchdog != nil {
		m.watchdog.Stop()
	}
	m.watchdog = time.AfterFunc(m.idleTimeout, func() {
		m.mu.Lock()
		active := m.holderID != "" && !m.closed
		idle := m.now().Sub(m.lastActivity)
		hasPressed := len(m.pressed) > 0 || len(m.pressedButtons) > 0
		if active && idle >= m.idleTimeout && hasPressed {
			m.releasePressedLocked()
		}
		leaseExpired := active && idle >= m.leaseTimeout
		m.mu.Unlock()
		if leaseExpired {
			m.Release("", "lease_timeout")
			return
		}
		if active {
			m.mu.Lock()
			if m.holderID != "" && !m.closed {
				m.resetWatchdogLocked()
			}
			m.mu.Unlock()
		}
	})
}

func (m *Manager) emitState(st ControlState) {
	if m.onState != nil {
		m.onState(st)
	}
}

/** warmCycleOrder：拿到控制权后先枚举一次窗口，第一次切窗不用再等枚举 */
func (m *Manager) warmCycleOrder() {
	wins, err := m.drv.Windows()
	if err != nil || len(wins) == 0 {
		return
	}
	m.mu.Lock()
	if len(m.cycleOrder) == 0 {
		order := make([]string, len(wins))
		for i, w := range wins {
			order[i] = w.ID
		}
		m.cycleOrder = order
	}
	m.mu.Unlock()
}

func containsID(ids []string, id string) bool { return indexOfID(ids, id) >= 0 }

func indexOfID(ids []string, id string) int {
	for i, v := range ids {
		if v == id {
			return i
		}
	}
	return -1
}

func normKey(k string) string {
	k = strings.ToLower(strings.TrimSpace(k))
	switch k {
	case "command", "super", "win", "windows":
		return "cmd"
	case "control":
		return "ctrl"
	case "option", "opt":
		return "alt"
	case "escape":
		return "esc"
	case "return":
		return "enter"
	case "del":
		return "delete"
	default:
		return k
	}
}
