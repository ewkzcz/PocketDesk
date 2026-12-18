//go:build windows

/**
 * Windows 控制驱动验证：反复枚举显示器与窗口不会耗尽 Go 运行时回调名额。
 */
package control

import "testing"

/**
 * TestWinDriverCallbacksDoNotLeak：连续调用超过 Go 回调上限（2000）的枚举操作仍保持稳定
 */
func TestWinDriverCallbacksDoNotLeak(t *testing.T) {
	drv := winDriver{}
	for i := range 2500 {
		displays, err := drv.Displays()
		if err != nil {
			t.Fatalf("第 %d 次获取显示器失败: %v", i+1, err)
		}
		if len(displays) == 0 {
			t.Fatalf("第 %d 次未获取到显示器", i+1)
		}
	}
	if _, err := drv.Windows(); err != nil {
		t.Fatalf("枚举窗口失败: %v", err)
	}
}
