/**
 * 电脑控制接口测试：权限开关拦截、独占锁、画面响应与 WebSocket 断连自动解锁防卡键。
 */
package httpapi

import (
	"bytes"
	"context"
	"io"
	"mime/multipart"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/gorilla/websocket"

	"github.com/ewkzcz/pocketdesk/server/internal/config"
	"github.com/ewkzcz/pocketdesk/server/internal/control"
	"github.com/ewkzcz/pocketdesk/server/internal/security"
	"github.com/ewkzcz/pocketdesk/server/internal/store"
)

type stubCtlDriver struct {
	mu      sync.Mutex
	keys    []string
	cleared int
	focused []string
}

func (s *stubCtlDriver) Capabilities() control.Capabilities {
	return control.Capabilities{
		Platform:             "darwin",
		Supported:            true,
		Mouse:                true,
		Keyboard:             true,
		Window:               true,
		Screen:               true,
		AccessibilityGranted: true,
		ScreenGranted:        true,
	}
}

func (s *stubCtlDriver) Displays() ([]control.Display, error) {
	return []control.Display{{ID: "d1", Name: "Main", Width: 1440, Height: 900, Scale: 2, Primary: true}}, nil
}
func (s *stubCtlDriver) CursorPos() (int, int, error) { return 100, 100, nil }
func (s *stubCtlDriver) MoveMouse(int, int) error     { return nil }
func (s *stubCtlDriver) MouseButton(string, bool) error {
	return nil
}
func (s *stubCtlDriver) Scroll(int, int) error { return nil }
func (s *stubCtlDriver) KeyEvent(k string, down bool, _ []string) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	dir := "up"
	if down {
		dir = "down"
	}
	s.keys = append(s.keys, k+":"+dir)
	return nil
}
func (s *stubCtlDriver) ClearModifiers() error {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.cleared++
	return nil
}
func (s *stubCtlDriver) TypeUnicode(string) error         { return nil }
func (s *stubCtlDriver) PasteText(string) error           { return nil }
func (s *stubCtlDriver) SetClipboardFiles([]string) error { return nil }
func (s *stubCtlDriver) Windows() ([]control.WindowInfo, error) {
	return []control.WindowInfo{{ID: "1:1", PID: 1, App: "Notes", Title: "Note 1", Active: true}}, nil
}
func (s *stubCtlDriver) FocusWindow(id string) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.focused = append(s.focused, id)
	return nil
}
func (s *stubCtlDriver) CaptureDisplay(string, int, int) (*control.ScreenFrame, error) {
	return &control.ScreenFrame{DisplayID: "d1", Width: 1440, Height: 900, ImageWidth: 720, ImageHeight: 450, Format: "jpeg", Data: []byte("fakejpeg")}, nil
}
func (s *stubCtlDriver) RequestPermissions(string) error { return nil }

func TestControlEndpointsAndWebSocketRelease(t *testing.T) {
	s := newTestServer(t)
	drv := &stubCtlDriver{}
	s.Control = control.New(control.Deps{
		Driver:         drv,
		Enabled:        func() bool { return s.Cfg.Get().Features.RemoteControl },
		BlockDangerous: func() bool { return s.Cfg.Get().Features.BlockDangerous },
	})
	defer s.Control.Close()

	tok := security.NewToken()
	if _, err := s.Store.CreateDevice(context.Background(), store.Device{
		ID: "dev1", Name: "Pixel", Platform: "android", TokenHash: security.HashToken(tok),
	}); err != nil {
		t.Fatal(err)
	}

	ts := httptest.NewServer(s.Handler())
	defer ts.Close()
	doReq := func(method, path string) (*http.Response, string) {
		req, _ := http.NewRequest(method, ts.URL+path, nil)
		req.Header.Set("Authorization", "Bearer "+tok)
		res, err := http.DefaultClient.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		defer res.Body.Close()
		b, _ := io.ReadAll(res.Body)
		return res, string(b)
	}

	// 默认关闭状态：返回 403
	res, _ := doReq("POST", "/api/control/lock")
	if res.StatusCode != 403 {
		t.Fatalf("默认关闭时加锁应返回 403，实际 %d", res.StatusCode)
	}

	// 开启开关后可查窗口、取画面并建立 WebSocket 控制通道
	if _, err := s.Cfg.Update(func(c *config.Config) { c.Features.RemoteControl = true }); err != nil {
		t.Fatal(err)
	}
	res, body := doReq("GET", "/api/control/windows")
	if res.StatusCode != 200 || !strings.Contains(body, "Note 1") {
		t.Fatalf("窗口枚举异常: %d %s", res.StatusCode, body)
	}
	res, body = doReq("GET", "/api/control/screen")
	if res.StatusCode != 200 || body != "fakejpeg" || res.Header.Get("X-PD-Logical-Width") != "1440" {
		t.Fatalf("画面接口异常: %d %s", res.StatusCode, body)
	}

	wsURL := "ws" + strings.TrimPrefix(ts.URL, "http") + "/control/ws"
	hdr := http.Header{"Authorization": {"Bearer " + tok}}
	conn, _, err := websocket.DefaultDialer.Dial(wsURL, hdr)
	if err != nil {
		t.Fatal(err)
	}
	var first map[string]any
	if err := conn.ReadJSON(&first); err != nil || first["type"] != "state" {
		t.Fatalf("首次应收到 state 消息: err=%v first=%v", err, first)
	}
	if err := conn.WriteJSON(map[string]any{"type": "key_down", "key": "shift"}); err != nil {
		t.Fatal(err)
	}
	if err := conn.WriteJSON(map[string]any{"type": "ping"}); err != nil {
		t.Fatal(err)
	}
	var pong map[string]any
	if err := conn.ReadJSON(&pong); err != nil || pong["type"] != "pong" {
		t.Fatalf("心跳响应异常: err=%v pong=%v", err, pong)
	}
	_ = conn.Close()

	// 断开 WebSocket 后必须自动释放控制锁和按住的修饰键
	deadline := time.Now().Add(2 * time.Second)
	for time.Now().Before(deadline) {
		drv.mu.Lock()
		done := !s.Control.State().Active && drv.cleared > 0
		drv.mu.Unlock()
		if done {
			return
		}
		time.Sleep(20 * time.Millisecond)
	}
	t.Fatal("WebSocket 关闭后未能自动释放控制锁或清零修饰键")
}

func TestControlUploadPastesIntoClipboard(t *testing.T) {
	s := newTestServer(t)
	s.DataDir = t.TempDir()
	drv := &stubCtlDriver{}
	s.Control = control.New(control.Deps{
		Driver:         drv,
		Enabled:        func() bool { return true },
		BlockDangerous: func() bool { return true },
	})
	defer s.Control.Close()
	tok := security.NewToken()
	if _, err := s.Store.CreateDevice(context.Background(), store.Device{ID: "dev1", Name: "Pixel", Platform: "android", TokenHash: security.HashToken(tok)}); err != nil {
		t.Fatal(err)
	}
	if _, err := s.Control.Acquire("dev1", "Pixel"); err != nil {
		t.Fatal(err)
	}
	var body bytes.Buffer
	mw := multipart.NewWriter(&body)
	part, err := mw.CreateFormFile("file", "photo.png")
	if err != nil {
		t.Fatal(err)
	}
	_, _ = part.Write([]byte("image-data"))
	_ = mw.Close()
	ts := httptest.NewServer(s.Handler())
	defer ts.Close()
	req, _ := http.NewRequest(http.MethodPost, ts.URL+"/api/control/file", &body)
	req.Header.Set("Authorization", "Bearer "+tok)
	req.Header.Set("Content-Type", mw.FormDataContentType())
	res, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	defer res.Body.Close()
	result, _ := io.ReadAll(res.Body)
	if res.StatusCode != http.StatusOK || !strings.Contains(string(result), "photo.png") {
		t.Fatalf("upload status=%d body=%s", res.StatusCode, result)
	}
	matches, _ := filepath.Glob(filepath.Join(s.DataDir, "uploads", "control", "*", "*photo.png"))
	if len(matches) != 1 {
		t.Fatalf("uploaded files = %v", matches)
	}
	if data, _ := os.ReadFile(matches[0]); string(data) != "image-data" {
		t.Fatalf("uploaded content = %q", data)
	}
}

func TestControlSetEnabledFromPhone(t *testing.T) {
	s := newTestServer(t)
	s.Control = control.New(control.Deps{
		Driver:         &stubCtlDriver{},
		Enabled:        func() bool { return s.Cfg.Get().Features.RemoteControl },
		BlockDangerous: func() bool { return s.Cfg.Get().Features.BlockDangerous },
	})
	defer s.Control.Close()

	tok := security.NewToken()
	if _, err := s.Store.CreateDevice(context.Background(), store.Device{
		ID: "dev1", Name: "Pixel", Platform: "android", TokenHash: security.HashToken(tok),
	}); err != nil {
		t.Fatal(err)
	}

	ts := httptest.NewServer(s.Handler())
	defer ts.Close()
	doReq := func(method, path, body string) (*http.Response, string) {
		req, _ := http.NewRequest(method, ts.URL+path, strings.NewReader(body))
		req.Header.Set("Authorization", "Bearer "+tok)
		req.Header.Set("Content-Type", "application/json")
		res, err := http.DefaultClient.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		defer res.Body.Close()
		b, _ := io.ReadAll(res.Body)
		return res, string(b)
	}

	// 手机端可以打开遥控开关，并立刻取得控制权
	res, body := doReq("POST", "/api/control/enabled", `{"enabled":true}`)
	if res.StatusCode != 200 || !strings.Contains(body, `"enabled":true`) {
		t.Fatalf("手机端开启遥控失败: %d %s", res.StatusCode, body)
	}
	if res, body = doReq("POST", "/api/control/lock", ""); res.StatusCode != 200 {
		t.Fatalf("开启后加锁失败: %d %s", res.StatusCode, body)
	}

	// 关闭开关时必须收回控制权，并把开关落盘为关闭
	res, body = doReq("POST", "/api/control/enabled", `{"enabled":false}`)
	if res.StatusCode != 200 || strings.Contains(body, `"active":true`) {
		t.Fatalf("手机端关闭遥控失败: %d %s", res.StatusCode, body)
	}
	if s.Cfg.Get().Features.RemoteControl {
		t.Fatal("关闭后配置里的遥控开关仍为开启")
	}
	if res, _ = doReq("POST", "/api/control/lock", ""); res.StatusCode != 403 {
		t.Fatalf("关闭后加锁应返回 403，实际 %d", res.StatusCode)
	}
}
