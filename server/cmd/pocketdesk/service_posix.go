//go:build !windows && !darwin

package main

import "os/exec"

/** startService：以独立后台进程启动服务 */
func startService(exe, _ string) error {
	c := exec.Command(exe, "serve")
	detach(c)
	if err := c.Start(); err != nil {
		return err
	}
	go c.Wait()
	return nil
}

/** prepareServiceExecutable：其他 Unix 平台直接使用当前程序 */
func prepareServiceExecutable(exe, _ string) (string, error) { return exe, nil }
