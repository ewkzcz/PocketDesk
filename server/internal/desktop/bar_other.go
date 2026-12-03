//go:build !darwin

/**
 * 控制状态浮条的非 macOS 占位：暂不提供独立浮条，沿用页面内的控制横幅。
 */
package desktop

import "errors"

/** RunControlBar：当前系统没有独立浮条实现 */
func RunControlBar(string) error { return errors.New("当前系统暂不支持独立控制浮条") }

/** SetControlBarText：无浮条时不做任何事 */
func SetControlBarText(string) {}

/** ControlBarRevoked：无浮条时永远为否 */
func ControlBarRevoked() bool { return false }

/** CloseControlBar：无浮条时不做任何事 */
func CloseControlBar() {}
