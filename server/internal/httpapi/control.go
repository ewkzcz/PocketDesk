/**
 * 电脑远程控制接口：状态查询、窗口切换、控制锁申请释放、压缩画面帧获取与实时 WebSocket 控制通道。
 */
package httpapi

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"os"
	"path"
	"path/filepath"
	"strconv"
	"strings"
	"time"

	"github.com/gorilla/websocket"

	"github.com/ewkzcz/pocketdesk/server/internal/config"
	"github.com/ewkzcz/pocketdesk/server/internal/control"
	"github.com/ewkzcz/pocketdesk/server/internal/naming"
)

func (s *Server) ctl() *control.Manager {
	if s.Control != nil {
		return s.Control
	}
	s.ctlOnce.Do(func() {
		s.ctlFallback = control.New(control.Deps{
			Enabled:        func() bool { return s.Cfg != nil && s.Cfg.Get().Features.RemoteControl },
			BlockDangerous: func() bool { return s.Cfg == nil || s.Cfg.Get().Features.BlockDangerous },
			DisplayPower:   s.Power,
			Audit: func(dev, act string, detail any) {
				if s.Store != nil {
					_ = s.Store.Audit(context.Background(), dev, act, detail)
				}
			},
			OnState: func(st control.ControlState) {
				if s.Hub != nil {
					s.Hub.PublishGlobal("control.state", st)
				}
			},
		})
	})
	return s.ctlFallback
}

func controlErrInfo(err error) (int, string, string) {
	switch {
	case errors.Is(err, control.ErrDisabled):
		return 403, "feature_disabled", "电脑端未开启远程控制功能"
	case errors.Is(err, control.ErrUnsupported):
		return 501, "unsupported", err.Error()
	case errors.Is(err, control.ErrLockedByOther):
		return 423, "locked", err.Error()
	case errors.Is(err, control.ErrNotHolder):
		return 409, "not_holder", err.Error()
	case errors.Is(err, control.ErrDangerousBlocked):
		return 403, "dangerous_blocked", err.Error()
	case errors.Is(err, control.ErrRateLimited):
		return 429, "rate_limited", err.Error()
	case errors.Is(err, control.ErrPhysicalOverride):
		return 423, "physical_override", err.Error()
	case errors.Is(err, control.ErrScreenLocked):
		return 423, "screen_locked", err.Error()
	case errors.Is(err, control.ErrSecureInput):
		return 423, "secure_input", err.Error()
	case errors.Is(err, control.ErrNoPermission):
		return 403, "permission_denied", err.Error()
	case errors.Is(err, control.ErrUIPIBlocked):
		return 403, "uipi_blocked", err.Error()
	default:
		return 400, "control_error", err.Error()
	}
}

func writeControlErr(w http.ResponseWriter, err error) {
	code, key, msg := controlErrInfo(err)
	writeJSON(w, code, map[string]string{"code": key, "message": msg})
}

/** controlStatus：查询电脑控制权限、显示拓扑与持锁状态 */
func (s *Server) controlStatus(w http.ResponseWriter, r *http.Request) {
	writeJSON(w, 200, s.ctl().State())
}

/** controlWindows：列出电脑当前可见窗口 */
func (s *Server) controlWindows(w http.ResponseWriter, r *http.Request) {
	list, err := s.ctl().Windows()
	if err != nil {
		writeControlErr(w, err)
		return
	}
	writeJSON(w, 200, map[string]any{"windows": list})
}

/** controlFocusWindow：激活并置顶指定窗口 */
func (s *Server) controlFocusWindow(w http.ResponseWriter, r *http.Request) {
	id := r.PathValue("id")
	if err := s.ctl().FocusWindow(deviceOf(r).ID, id); err != nil {
		writeControlErr(w, err)
		return
	}
	writeJSON(w, 200, map[string]bool{"ok": true})
}

/** controlAcquire：申请或续期控制权并激活防熄屏 */
func (s *Server) controlAcquire(w http.ResponseWriter, r *http.Request) {
	dev := deviceOf(r)
	st, err := s.ctl().Acquire(dev.ID, dev.Name)
	if err != nil {
		writeControlErr(w, err)
		return
	}
	writeJSON(w, 200, st)
}

/** controlRelease：主动释放控制权与防熄屏 */
func (s *Server) controlRelease(w http.ResponseWriter, r *http.Request) {
	dev := deviceOf(r)
	st := s.ctl().Release(dev.ID, "client_release")
	writeJSON(w, 200, st)
}

/** controlSetEnabled：手机端手动开关远程控制，关闭时立刻断开当前控制并释放按键 */
func (s *Server) controlSetEnabled(w http.ResponseWriter, r *http.Request) {
	var in struct {
		Enabled bool `json:"enabled"`
	}
	if err := readJSON(r, &in); err != nil {
		writeErr(w, r, err)
		return
	}
	if s.Cfg == nil {
		writeControlErr(w, control.ErrDisabled)
		return
	}
	if !in.Enabled {
		s.ctl().Revoke()
	}
	cfg, err := s.Cfg.Update(func(c *config.Config) {
		c.Features.RemoteControl = in.Enabled
	})
	if err != nil {
		writeErr(w, r, err)
		return
	}
	if s.Hub != nil {
		s.Hub.PublishGlobal("host.status", map[string]any{"features": cfg.Features})
	}
	writeJSON(w, 200, s.ctl().State())
}

/** controlScreen：获取压缩后的显示器画面用于绝对坐标点选 */
func (s *Server) controlScreen(w http.ResponseWriter, r *http.Request) {
	q := r.URL.Query()
	maxEdge, _ := strconv.Atoi(q.Get("maxEdge"))
	if maxEdge <= 0 || maxEdge > 2560 {
		maxEdge = 1280
	}
	quality, _ := strconv.Atoi(q.Get("quality"))
	if quality <= 0 || quality > 95 {
		quality = 65
	}
	frame, err := s.ctl().CaptureScreen(q.Get("displayId"), maxEdge, quality)
	if err != nil {
		writeControlErr(w, err)
		return
	}
	w.Header().Set("Content-Type", "image/jpeg")
	w.Header().Set("Cache-Control", "no-store")
	w.Header().Set("X-PD-Display-Id", frame.DisplayID)
	w.Header().Set("X-PD-Logical-Width", strconv.Itoa(frame.Width))
	w.Header().Set("X-PD-Logical-Height", strconv.Itoa(frame.Height))
	w.Header().Set("X-PD-Image-Width", strconv.Itoa(frame.ImageWidth))
	w.Header().Set("X-PD-Image-Height", strconv.Itoa(frame.ImageHeight))
	_, _ = w.Write(frame.Data)
}

/** controlUpload：接收图片或文件，保存到受控电脑后放入剪贴板并粘贴到当前窗口 */
func (s *Server) controlUpload(w http.ResponseWriter, r *http.Request) {
	dev := deviceOf(r)
	if err := s.ctl().Execute(dev.ID, control.Command{Type: "heartbeat"}); err != nil {
		writeControlErr(w, err)
		return
	}
	mr, err := r.MultipartReader()
	if err != nil {
		writeErr(w, r, errf(400, "bad_form", "请选择要上传的图片或文件"))
		return
	}
	dataDir := s.DataDir
	if dataDir == "" {
		dataDir = os.TempDir()
	}
	dir := filepath.Join(dataDir, "uploads", "control", naming.DateFolder(time.Now()))
	if err := os.MkdirAll(dir, 0o700); err != nil {
		writeErr(w, r, err)
		return
	}
	type uploadedFile struct {
		Name string `json:"name"`
		Path string `json:"path"`
		Size int64  `json:"size"`
	}
	var files []uploadedFile
	var paths []string
	for {
		part, err := mr.NextPart()
		if errors.Is(err, io.EOF) {
			break
		}
		if err != nil {
			writeErr(w, r, errf(400, "upload_failed", "上传中断"))
			return
		}
		name := path.Base(strings.ReplaceAll(part.FileName(), "\\", "/"))
		if part.FormName() != "file" || name == "" || name == "." {
			part.Close()
			continue
		}
		tmp, err := os.CreateTemp(dir, ".pd-control-*")
		if err != nil {
			part.Close()
			writeErr(w, r, err)
			return
		}
		size, err := io.Copy(tmp, http.MaxBytesReader(w, part, 2<<30))
		tmp.Close()
		part.Close()
		if err != nil {
			os.Remove(tmp.Name())
			writeErr(w, r, errf(400, "upload_failed", name+"：上传中断"))
			return
		}
		final, err := naming.Place(tmp.Name(), dir, name)
		if err != nil {
			os.Remove(tmp.Name())
			writeErr(w, r, err)
			return
		}
		full := filepath.Join(dir, final)
		paths = append(paths, full)
		files = append(files, uploadedFile{Name: final, Path: full, Size: size})
	}
	if len(paths) == 0 {
		writeErr(w, r, errf(400, "empty", "请选择要上传的图片或文件"))
		return
	}
	if err := s.ctl().PasteFiles(dev.ID, paths); err != nil {
		writeControlErr(w, err)
		return
	}
	if s.Store != nil {
		_ = s.Store.Audit(r.Context(), dev.ID, "control.upload", map[string]int{"count": len(files)})
	}
	writeJSON(w, 200, map[string]any{"files": files})
}

/** controlSocket：实时鼠标、键盘、文本与状态控制通道 */
func (s *Server) controlSocket(w http.ResponseWriter, r *http.Request) {
	dev := deviceOf(r)
	ctl := s.ctl()
	st, err := ctl.Acquire(dev.ID, dev.Name)
	if err != nil {
		writeControlErr(w, err)
		return
	}
	c, err := upgrader.Upgrade(w, r, nil)
	if err != nil {
		ctl.Release(dev.ID, "upgrade_failed")
		return
	}
	conn := &wsConn{c: c}
	defer func() {
		ctl.Release(dev.ID, "ws_close")
		_ = c.Close()
	}()
	_ = conn.writeJSON(map[string]any{"type": "state", "state": st})

	done := make(chan struct{})
	defer close(done)
	go func() {
		t := time.NewTicker(15 * time.Second)
		defer t.Stop()
		for {
			select {
			case <-done:
				return
			case <-t.C:
				if conn.writeJSON(map[string]string{"type": "ping"}) != nil {
					return
				}
			}
		}
	}()

	for {
		_ = c.SetReadDeadline(time.Now().Add(readWait))
		typ, data, err := c.ReadMessage()
		if err != nil {
			return
		}
		if typ != websocket.TextMessage {
			continue
		}
		var cmd control.Command
		if json.Unmarshal(data, &cmd) != nil {
			continue
		}
		if cmd.Type == "ping" || cmd.Type == "heartbeat" {
			if err := ctl.HandleHeartbeat(dev.ID); err != nil {
				_, key, msg := controlErrInfo(err)
				_ = conn.writeJSON(map[string]string{"type": "error", "code": key, "message": msg})
				return
			}
			_ = conn.writeJSON(map[string]string{"type": "pong"})
			continue
		}
		if err := ctl.Execute(dev.ID, cmd); err != nil {
			_, key, msg := controlErrInfo(err)
			_ = conn.writeJSON(map[string]string{"type": "error", "code": key, "message": msg})
			if errors.Is(err, control.ErrNotHolder) || errors.Is(err, control.ErrDisabled) {
				return
			}
		} else if cmd.Type == "set_display" {
			_ = conn.writeJSON(map[string]any{"type": "state", "state": ctl.State()})
		}
	}
}

/** adminControlState：桌面端查询远程控制当前状态 */
func (s *Server) adminControlState(w http.ResponseWriter, r *http.Request) {
	writeJSON(w, 200, s.ctl().State())
}

/** adminControlWindows：桌面端自查可切换的窗口列表 */
func (s *Server) adminControlWindows(w http.ResponseWriter, r *http.Request) {
	list, err := s.ctl().Windows()
	if err != nil {
		writeControlErr(w, err)
		return
	}
	writeJSON(w, 200, map[string]any{"windows": list})
}

/** adminControlFocus：桌面端手动切到指定窗口，便于排查切窗问题 */
func (s *Server) adminControlFocus(w http.ResponseWriter, r *http.Request) {
	var in struct {
		ID string `json:"id"`
	}
	_ = readJSON(r, &in)
	if in.ID == "" {
		writeJSON(w, 400, map[string]string{"message": "缺少窗口编号"})
		return
	}
	if err := s.ctl().FocusWindow(deviceOf(r).ID, in.ID); err != nil {
		writeControlErr(w, err)
		return
	}
	writeJSON(w, 200, map[string]bool{"ok": true})
}

/** adminControlCycle：桌面端手动切下一个/上一个窗口 */
func (s *Server) adminControlCycle(w http.ResponseWriter, r *http.Request) {
	var in struct {
		Dir int `json:"dir"`
	}
	_ = readJSON(r, &in)
	dir := 1
	if in.Dir < 0 {
		dir = -1
	}
	if err := s.ctl().CycleWindow(deviceOf(r).ID, dir); err != nil {
		writeControlErr(w, err)
		return
	}
	writeJSON(w, 200, map[string]bool{"ok": true})
}

/** adminControlRevoke：桌面端急停按钮，立刻断开手机控制并释放全部按键 */
func (s *Server) adminControlRevoke(w http.ResponseWriter, r *http.Request) {
	st := s.ctl().Revoke()
	writeJSON(w, 200, st)
}

/** adminControlPermissions：本机触发系统权限授权弹窗 */
func (s *Server) adminControlPermissions(w http.ResponseWriter, r *http.Request) {
	var in struct {
		Kind string `json:"kind"`
	}
	_ = readJSON(r, &in)
	if err := s.ctl().RequestPermissions(in.Kind); err != nil {
		writeErr(w, r, err)
		return
	}
	writeJSON(w, 200, s.ctl().State())
}
