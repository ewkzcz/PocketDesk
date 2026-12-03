//go:build windows

/**
 * Windows 截屏：复用控制驱动捕获主显示器并保存为 PNG 文件。
 */
package httpapi

import (
	"bytes"
	"errors"
	"image/jpeg"
	"image/png"
	"os"

	"github.com/ewkzcz/pocketdesk/server/internal/control"
)

/** errScreenDenied：仅 macOS 会出现的屏幕录制权限错误 */
var errScreenDenied = errors.New("没有屏幕录制权限")

/** captureScreen：截取 Windows 主显示器存成 PNG 文件 */
func captureScreen(file string) error {
	mgr := control.New(control.Deps{Enabled: func() bool { return true }})
	defer mgr.Close()
	frame, err := mgr.CaptureScreen("", 8192, 95)
	if err != nil {
		return err
	}
	img, err := jpeg.Decode(bytes.NewReader(frame.Data))
	if err != nil {
		return err
	}
	f, err := os.Create(file)
	if err != nil {
		return err
	}
	defer f.Close()
	return png.Encode(f, img)
}
