//go:build !darwin && !windows

/**
 * 其他系统的软件检索占位：暂不支持远程打开软件。
 */
package apps

import "errors"

func scan() []App { return nil }

func launch(string) error { return errors.New("当前系统暂不支持远程打开软件") }
