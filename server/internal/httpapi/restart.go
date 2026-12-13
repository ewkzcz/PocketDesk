/**
 * 重启电脑端服务：授权变化后让新进程重新读取系统权限。
 */
package httpapi

import (
	"net/http"
	"os"
	"os/exec"
	"runtime"
	"time"
)

/** adminRestart：重新拉起电脑端服务（新进程等旧进程退出后再启动） */
func (s *Server) adminRestart(w http.ResponseWriter, r *http.Request) {
	exe, err := os.Executable()
	if err != nil {
		writeErr(w, r, err)
		return
	}
	var cmd *exec.Cmd
	if runtime.GOOS == "windows" {
		cmd = exec.Command("cmd", "/c", "timeout /t 2 /nobreak >nul & \"%PD_EXE%\" serve")
	} else {
		cmd = exec.Command("/bin/sh", "-c", "sleep 2; exec \"$PD_EXE\" serve")
	}
	cmd.Env = append(os.Environ(), "PD_EXE="+exe)
	detachRestart(cmd)
	if err := cmd.Start(); err != nil {
		writeErr(w, r, errf(500, "restart_failed", "重启服务失败"))
		return
	}
	writeJSON(w, 200, map[string]bool{"ok": true})
	go func() {
		time.Sleep(600 * time.Millisecond)
		if s.Quit != nil {
			s.Quit()
		}
	}()
}
