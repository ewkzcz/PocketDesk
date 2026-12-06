//go:build windows

package httpapi

import "os/exec"

func setPreviewProcGroup(*exec.Cmd) {}

func stopPreviewProcGroup(cmd *exec.Cmd) {
	if cmd != nil && cmd.Process != nil {
		_ = cmd.Process.Kill()
	}
}

func killPreviewProcGroup(cmd *exec.Cmd) {
	if cmd != nil && cmd.Process != nil {
		_ = cmd.Process.Kill()
	}
}
