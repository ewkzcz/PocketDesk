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
	"regexp"
	"strconv"
	"strings"
	"syscall"

	"golang.org/x/sys/windows"
)

var (
	npmExePattern  = regexp.MustCompile(`"(?:%dp0%|%~dp0)[\\/]*([^"\r\n]+\.exe)"\s+%\*`)
	npmNodePattern = regexp.MustCompile(`"%_prog%"\s+"(?:%dp0%|%~dp0)[\\/]*([^"\r\n]+\.(?:js|mjs|cjs))"\s+%\*`)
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

func resolveBatchCommand(bin string, args []string) (string, []string) {
	if !isBatchScript(bin) {
		return bin, args
	}
	raw, err := os.ReadFile(bin)
	if err != nil {
		return cmdExe(), append([]string{"/d", "/c", bin}, args...)
	}
	dir := filepath.Dir(bin)
	text := string(raw)
	if m := npmExePattern.FindStringSubmatch(text); len(m) == 2 {
		target := filepath.Join(dir, filepath.FromSlash(strings.ReplaceAll(m[1], `\`, `/`)))
		if _, err := os.Stat(target); err == nil {
			return target, args
		}
	}
	if m := npmNodePattern.FindStringSubmatch(text); len(m) == 2 {
		script := filepath.Join(dir, filepath.FromSlash(strings.ReplaceAll(m[1], `\`, `/`)))
		if _, err := os.Stat(script); err == nil {
			nodeBin := filepath.Join(dir, "node.exe")
			if _, err := os.Stat(nodeBin); err != nil {
				if p, err := LookPath("node"); err == nil {
					nodeBin = p
				} else {
					nodeBin = ""
				}
			}
			if nodeBin != "" {
				return nodeBin, append([]string{script}, args...)
			}
		}
	}
	return cmdExe(), append([]string{"/d", "/c", bin}, args...)
}

/** command：构造跨平台子进程命令，优先解开 npm 批处理包装直接启动目标程序，否则通过 cmd.exe 执行 */
func command(bin string, args ...string) *exec.Cmd {
	exe, argv := resolveBatchCommand(bin, args)
	return exec.Command(exe, argv...)
}

/** commandContext：构造带超时的跨平台子进程命令，优先解开 npm 批处理包装直接启动目标程序 */
func commandContext(ctx context.Context, bin string, args ...string) *exec.Cmd {
	exe, argv := resolveBatchCommand(bin, args)
	return exec.CommandContext(ctx, exe, argv...)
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
