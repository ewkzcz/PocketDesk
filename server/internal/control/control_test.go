/**
 * 电脑控制单元验证：控制锁、断连防卡键、防熄屏租约、高危拦截、速率限制、物理操作退让与审计脱敏。
 */
package control

import (
	"fmt"
	"sync"
	"testing"
	"time"

	"github.com/ewkzcz/pocketdesk/server/internal/power"
)

type fakeDriver struct {
	mu         sync.Mutex
	caps       Capabilities
	displays   []Display
	curX, curY int
	moves      [][2]int
	clicks     []string
	keys       []string
	cleared    int
	typed      []string
	pasted     []string
	clipboard  []string
	windows    []WindowInfo
	focused    []string
	frame      *ScreenFrame
}

func newFakeDriver() *fakeDriver {
	return &fakeDriver{
		caps: Capabilities{
			Platform:             "darwin",
			Supported:            true,
			Mouse:                true,
			Keyboard:             true,
			Window:               true,
			Screen:               true,
			AccessibilityGranted: true,
			ScreenGranted:        true,
		},
		displays: []Display{
			{ID: "d1", Name: "主显示器", X: 0, Y: 0, Width: 1920, Height: 1080, Scale: 2, Primary: true},
			{ID: "d2", Name: "副显示器", X: 1920, Y: 0, Width: 1920, Height: 1080, Scale: 1, Primary: false},
		},
		windows: []WindowInfo{
			{ID: "100:1", PID: 100, App: "Code", Title: "main.go", Active: true},
		},
		frame: &ScreenFrame{DisplayID: "d1", Width: 1920, Height: 1080, ImageWidth: 1280, ImageHeight: 720, Format: "jpeg", Data: []byte("jpg")},
	}
}

func (f *fakeDriver) Capabilities() Capabilities {
	f.mu.Lock()
	defer f.mu.Unlock()
	return f.caps
}

func (f *fakeDriver) Displays() ([]Display, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	return append([]Display(nil), f.displays...), nil
}

func (f *fakeDriver) CursorPos() (int, int, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	return f.curX, f.curY, nil
}

func (f *fakeDriver) MoveMouse(x, y int) error {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.curX, f.curY = x, y
	f.moves = append(f.moves, [2]int{x, y})
	return nil
}

func (f *fakeDriver) MouseButton(button string, down bool) error {
	f.mu.Lock()
	defer f.mu.Unlock()
	st := "up"
	if down {
		st = "down"
	}
	f.clicks = append(f.clicks, button+":"+st)
	return nil
}

func (f *fakeDriver) Scroll(dx, dy int) error { return nil }

func (f *fakeDriver) KeyEvent(key string, down bool, _ []string) error {
	f.mu.Lock()
	defer f.mu.Unlock()
	st := "up"
	if down {
		st = "down"
	}
	f.keys = append(f.keys, key+":"+st)
	return nil
}

func (f *fakeDriver) ClearModifiers() error {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.cleared++
	return nil
}

func (f *fakeDriver) TypeUnicode(text string) error {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.typed = append(f.typed, text)
	return nil
}

func (f *fakeDriver) PasteText(text string) error {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.pasted = append(f.pasted, text)
	return nil
}

func (f *fakeDriver) SetClipboardFiles(paths []string) error {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.clipboard = append([]string(nil), paths...)
	return nil
}

func (f *fakeDriver) Windows() ([]WindowInfo, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	return append([]WindowInfo(nil), f.windows...), nil
}

func (f *fakeDriver) FocusWindow(id string) error {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.focused = append(f.focused, id)
	return nil
}

func (f *fakeDriver) CaptureDisplay(displayID string, maxEdge, quality int) (*ScreenFrame, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	return f.frame, nil
}

func (f *fakeDriver) RequestPermissions(string) error { return nil }

func TestLockDisplayAwakeAndKillSwitch(t *testing.T) {
	drv := newFakeDriver()
	enabled := false
	cur := time.Date(2026, 12, 3, 12, 0, 0, 0, time.UTC)
	var audits []string
	dp := power.NewDisplay(time.Hour)
	defer dp.Close()

	mgr := New(Deps{
		Driver:       drv,
		Enabled:      func() bool { return enabled },
		DisplayPower: dp,
		Audit: func(dev, act string, detail any) {
			audits = append(audits, dev+":"+act)
		},
	})
	mgr.now = func() time.Time { return cur }
	defer mgr.Close()

	if _, err := mgr.Acquire("d1", "Phone A"); err != ErrDisabled {
		t.Fatalf("关闭状态下应拒绝控制: %v", err)
	}
	enabled = true
	st, err := mgr.Acquire("d1", "Phone A")
	if err != nil || !st.Active || !st.DisplayAwake || !dp.Holding() {
		t.Fatalf("加锁并防熄屏失败: err=%v st=%+v", err, st)
	}
	if _, err := mgr.Acquire("d2", "Phone B"); err != ErrLockedByOther {
		t.Fatalf("锁持有期应互斥: %v", err)
	}

	// 按下修饰键后被桌面端急停，必须自动松开按键并取消防熄屏
	if err := mgr.Execute("d1", Command{Type: "key_down", Key: "cmd"}); err != nil {
		t.Fatal(err)
	}
	st = mgr.Revoke()
	if st.Active || dp.Holding() {
		t.Fatalf("急停后应立刻释放锁和防熄屏: %+v", st)
	}
	drv.mu.Lock()
	gotKeys := append([]string(nil), drv.keys...)
	gotCleared := drv.cleared
	drv.mu.Unlock()
	if len(gotKeys) != 2 || gotKeys[1] != "cmd:up" || gotCleared == 0 {
		t.Fatalf("急停未松开已按修饰键: keys=%v cleared=%d", gotKeys, gotCleared)
	}
	if len(audits) != 2 || audits[0] != "d1:control.lock" || audits[1] != "d1:control.unlock" {
		t.Fatalf("审计记录异常: %v", audits)
	}
}

func TestPasteFilesUsesFileClipboardAndShortcut(t *testing.T) {
	drv := newFakeDriver()
	mgr := New(Deps{Driver: drv, Enabled: func() bool { return true }, BlockDangerous: func() bool { return true }})
	defer mgr.Close()
	if _, err := mgr.Acquire("d1", "测试设备"); err != nil {
		t.Fatal(err)
	}
	if err := mgr.PasteFiles("d1", []string{"/tmp/a.png", "/tmp/b.pdf"}); err != nil {
		t.Fatal(err)
	}
	if got := fmt.Sprint(drv.clipboard); got != "[/tmp/a.png /tmp/b.pdf]" {
		t.Fatalf("clipboard = %s", got)
	}
	if got := fmt.Sprint(drv.keys); got != "[cmd:down v:down v:up cmd:up]" {
		t.Fatalf("keys = %s", got)
	}
}

func TestDangerousShortcutSecureInputAndAuditSanitization(t *testing.T) {
	drv := newFakeDriver()
	enabled := true
	var auditDetails []any
	mgr := New(Deps{
		Driver:  drv,
		Enabled: func() bool { return enabled },
		Audit: func(_, act string, detail any) {
			if act == "control.text" {
				auditDetails = append(auditDetails, detail)
			}
		},
	})
	defer mgr.Close()
	if _, err := mgr.Acquire("d1", "Phone"); err != nil {
		t.Fatal(err)
	}

	if err := mgr.Execute("d1", Command{Type: "shortcut", Mods: []string{"cmd", "ctrl"}, Key: "q"}); err != ErrDangerousBlocked {
		t.Fatalf("应拦截 macOS 锁屏快捷键: %v", err)
	}
	drv.mu.Lock()
	drv.caps.Platform = "windows"
	drv.mu.Unlock()
	if err := mgr.Execute("d1", Command{Type: "shortcut", Mods: []string{"win"}, Key: "l"}); err != ErrDangerousBlocked {
		t.Fatalf("应拦截 Windows 锁屏快捷键: %v", err)
	}

	if err := mgr.Execute("d1", Command{Type: "text", Text: "你好secretPassword"}); err != nil {
		t.Fatal(err)
	}
	if len(auditDetails) != 1 {
		t.Fatalf("文本输入应记录脱敏审计")
	}
	m, ok := auditDetails[0].(map[string]int)
	if !ok || m["len"] != len([]rune("你好secretPassword")) {
		t.Fatalf("审计只应包含字数不含明文: %#v", auditDetails[0])
	}

	drv.mu.Lock()
	drv.caps.SecureInput = true
	drv.mu.Unlock()
	if err := mgr.Execute("d1", Command{Type: "text", Text: "123456"}); err != ErrSecureInput {
		t.Fatalf("安全输入状态下应明确返回 ErrSecureInput: %v", err)
	}
}

func TestPhysicalOverrideRateLimitAndMultiDisplayMove(t *testing.T) {
	drv := newFakeDriver()
	cur := time.Date(2026, 12, 3, 12, 0, 0, 0, time.UTC)
	mgr := New(Deps{
		Driver:  drv,
		Enabled: func() bool { return true },
	})
	mgr.now = func() time.Time { return cur }
	defer mgr.Close()
	if _, err := mgr.Acquire("d1", "Phone"); err != nil {
		t.Fatal(err)
	}

	// 绝对定位到副屏正中
	if err := mgr.Execute("d1", Command{Type: "move_abs", DisplayID: "d2", NX: 0.5, NY: 0.5}); err != nil {
		t.Fatal(err)
	}
	x, y, _ := drv.CursorPos()
	if x < 2800 || x > 2950 || y < 500 || y > 580 {
		t.Fatalf("副屏绝对坐标换算偏差: (%d,%d)", x, y)
	}

	// 模拟 200ms 后本地物理鼠标被拖走 300px
	cur = cur.Add(200 * time.Millisecond)
	drv.mu.Lock()
	drv.curX += 300
	drv.mu.Unlock()
	if err := mgr.Execute("d1", Command{Type: "click", Button: "left"}); err != ErrPhysicalOverride {
		t.Fatalf("物理鼠标移动后应暂停远控: %v", err)
	}
	// 3 秒过后恢复
	cur = cur.Add(4 * time.Second)
	if err := mgr.Execute("d1", Command{Type: "click", Button: "left"}); err != nil {
		t.Fatalf("让出期结束后应恢复: %v", err)
	}

	// 速率限制测试
	var rateErr error
	for range 250 {
		if err := mgr.Execute("d1", Command{Type: "move_rel", DX: 1, DY: 0}); err != nil {
			rateErr = err
			break
		}
	}
	if rateErr != ErrRateLimited {
		t.Fatalf("高频移动应触发限流: %v", rateErr)
	}
}

func TestCycleWindowOrder(t *testing.T) {
	drv := newFakeDriver()
	drv.windows = []WindowInfo{
		{ID: "100:0", PID: 100, App: "Code", Title: "a", Active: true},
		{ID: "100:1", PID: 100, App: "Code", Title: "b"},
		{ID: "200:0", PID: 200, App: "Notes", Title: "c"},
	}
	m := New(Deps{Driver: drv, Enabled: func() bool { return true }})
	if _, err := m.Acquire("dev", "Phone"); err != nil {
		t.Fatal(err)
	}
	if err := m.CycleWindow("dev", 1); err != nil {
		t.Fatal(err)
	}
	if err := m.CycleWindow("dev", -1); err != nil {
		t.Fatal(err)
	}
	got := drv.focused
	if len(got) != 2 || got[0] != "100:1" || got[1] != "100:0" {
		t.Fatalf("切窗顺序异常: %v", got)
	}
}
