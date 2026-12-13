//go:build !windows

package httpapi

import (
	"os/exec"
	"syscall"
)

func detachRestart(cmd *exec.Cmd) {
	cmd.SysProcAttr = &syscall.SysProcAttr{Setsid: true}
}
