//go:build darwin

/**
 * macOS 防休眠：通过系统自带的 caffeinate 创建电源断言，结束进程即解除。
 */
package power

import (
	"os"
	"os/exec"
	"strconv"
)

/** darwinHolder：caffeinate 子进程 */
type darwinHolder struct {
	args []string
	cmd  *exec.Cmd
}

/** newHolder：创建 macOS 防系统休眠实现 */
func newHolder() holder { return &darwinHolder{args: []string{"-i", "-w"}} }

/** newDisplayHolder：创建 macOS 防熄屏实现（同时唤醒并阻止显示器睡眠） */
func newDisplayHolder() holder { return &darwinHolder{args: []string{"-d", "-i", "-u", "-w"}} }

/** Hold：启动 caffeinate，服务进程退出时自动解除 */
func (d *darwinHolder) Hold() error {
	args := append(append([]string{}, d.args...), strconv.Itoa(os.Getpid()))
	cmd := exec.Command("/usr/bin/caffeinate", args...)
	if err := cmd.Start(); err != nil {
		return err
	}
	d.cmd = cmd
	go cmd.Wait()
	return nil
}

/** Release：结束 caffeinate */
func (d *darwinHolder) Release() {
	if d.cmd != nil && d.cmd.Process != nil {
		d.cmd.Process.Kill()
	}
	d.cmd = nil
}
