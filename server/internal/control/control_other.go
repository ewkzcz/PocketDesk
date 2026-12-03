//go:build !darwin && !windows

/**
 * 其他系统占位实现：不支持原生鼠键与窗口控制。
 */
package control

import "runtime"

type nopDriver struct{}

func newDriver() Driver { return nopDriver{} }

func (nopDriver) Capabilities() Capabilities {
	return Capabilities{Platform: runtime.GOOS}
}

func (nopDriver) Displays() ([]Display, error)                    { return nil, ErrUnsupported }
func (nopDriver) CursorPos() (int, int, error)                    { return 0, 0, ErrUnsupported }
func (nopDriver) MoveMouse(int, int) error                        { return ErrUnsupported }
func (nopDriver) MouseButton(string, bool) error                  { return ErrUnsupported }
func (nopDriver) Scroll(int, int) error                           { return ErrUnsupported }
func (nopDriver) KeyEvent(string, bool, []string) error           { return ErrUnsupported }
func (nopDriver) ClearModifiers() error                           { return nil }
func (nopDriver) TypeUnicode(string) error                        { return ErrUnsupported }
func (nopDriver) PasteText(string) error                          { return ErrUnsupported }
func (nopDriver) Windows() ([]WindowInfo, error)                  { return nil, ErrUnsupported }
func (nopDriver) FocusWindow(string) error                        { return ErrUnsupported }
func (nopDriver) CaptureDisplay(string, int, int) (*ScreenFrame, error) {
	return nil, ErrUnsupported
}
func (nopDriver) RequestPermissions(string) error { return ErrUnsupported }
