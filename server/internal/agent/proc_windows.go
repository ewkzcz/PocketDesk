//go:build windows

/**
 * Windows 的新进程组设置、中断（Ctrl+Break 控制台事件）与强制结束。
 */
package agent

import (
	"context"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"

	"golang.org/x/sys/windows"
)

func isBatchScript(bin string) bool {
	ext := strings.ToLower(filepath.Ext(bin))
	return ext == ".cmd" || ext == ".bat"
}

func cmdExe() string {
	if c := os.Getenv("ComSpec"); c != "" {
		return c
	}
	return "cmd.exe"
}

/** command：构造跨平台子进程命令，.cmd / .bat 通过 cmd.exe 执行 */
func command(bin string, args ...string) *exec.Cmd {
	if isBatchScript(bin) {
		return exec.Command(cmdExe(), append([]string{"/d", "/c", bin}, args...)...)
	}
	return exec.Command(bin, args...)
}

/** commandContext：构造带超时的跨平台子进程命令，.cmd / .bat 通过 cmd.exe 执行 */
func commandContext(ctx context.Context, bin string, args ...string) *exec.Cmd {
	if isBatchScript(bin) {
		return exec.CommandContext(ctx, cmdExe(), append([]string{"/d", "/c", bin}, args...)...)
	}
	return exec.CommandContext(ctx, bin, args...)
}

/** setHiddenAttr：隐藏探针命令的控制台窗口 */
func setHiddenAttr(cmd *exec.Cmd) {
	cmd.SysProcAttr = &syscall.SysProcAttr{HideWindow: true}
}

/** setProcAttr：新进程组且不弹出控制台窗口 */
func setProcAttr(cmd *exec.Cmd) {
	cmd.SysProcAttr = &syscall.SysProcAttr{
		CreationFlags: windows.CREATE_NEW_PROCESS_GROUP,
		HideWindow:    true,
	}
}

/** interruptProcess：向进程组发送 Ctrl+Break */
func interruptProcess(cmd *exec.Cmd) error {
	if cmd.Process == nil {
		return nil
	}
	return windows.GenerateConsoleCtrlEvent(windows.CTRL_BREAK_EVENT, uint32(cmd.Process.Pid))
}

/** killProcess：结束进程树 */
func killProcess(cmd *exec.Cmd) {
	if cmd.Process == nil {
		return
	}
	kill := exec.Command("taskkill", "/T", "/F", "/PID", strconv.Itoa(cmd.Process.Pid))
	kill.SysProcAttr = &syscall.SysProcAttr{HideWindow: true}
	if kill.Run() != nil {
		cmd.Process.Kill()
	}
}
