//go:build windows

package main

import (
	"os"
	"os/exec"
	"path/filepath"
	"syscall"
)

/** detach：后台服务不带控制台窗口，关闭桌面应用后继续运行 */
func detach(c *exec.Cmd) {
	const detachedProcess, newGroup, noWindow = 0x00000008, 0x00000200, 0x08000000
	c.SysProcAttr = &syscall.SysProcAttr{CreationFlags: detachedProcess | newGroup | noWindow, HideWindow: true}
}

/**
 * startService：以独立后台进程启动服务，并把标准错误重定向到日志文件，保留运行时异常输出
 */
func startService(exe, dataDir string) error {
	c := exec.Command(exe, "serve")
	detach(c)
	var logFile *os.File
	if dataDir != "" {
		logDir := filepath.Join(dataDir, "logs")
		if os.MkdirAll(logDir, 0o700) == nil {
			p := filepath.Join(logDir, "service-stderr.log")
			if st, err := os.Stat(p); err == nil && st.Size() > 2<<20 {
				_ = os.Remove(p)
			}
			if f, err := os.OpenFile(p, os.O_CREATE|os.O_APPEND|os.O_WRONLY, 0o600); err == nil {
				logFile = f
				c.Stderr = f
			}
		}
	}
	if err := c.Start(); err != nil {
		if logFile != nil {
			_ = logFile.Close()
		}
		return err
	}
	if logFile != nil {
		_ = logFile.Close()
	}
	go c.Wait()
	return nil
}

/** prepareServiceExecutable：Windows 直接使用当前程序 */
func prepareServiceExecutable(exe, _ string) (string, error) { return exe, nil }
