//go:build windows

package httpapi

import (
	"os/exec"
	"syscall"
)

func detachRestart(cmd *exec.Cmd) {
	// DETACHED_PROCESS：不跟着管理页窗口一起退出
	cmd.SysProcAttr = &syscall.SysProcAttr{CreationFlags: 0x00000008}
}
