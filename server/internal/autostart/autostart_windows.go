//go:build windows

/**
 * Windows：用户级计划任务（登录时启动，不需要管理员权限），并在「发送到」目录放一个发送脚本。
 */
package autostart

import (
	"bytes"
	"encoding/binary"
	"encoding/xml"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"syscall"
	"unicode/utf16"
)

/** sendToPath：「发送到」菜单中的脚本位置 */
func sendToPath() string {
	return filepath.Join(os.Getenv("APPDATA"), `Microsoft\Windows\SendTo`, "PocketDesk.cmd")
}

/** run：隐藏窗口执行命令 */
func run(name string, args ...string) ([]byte, error) {
	cmd := exec.Command(name, args...)
	cmd.SysProcAttr = &syscall.SysProcAttr{HideWindow: true}
	return cmd.CombinedOutput()
}

/**
 * taskXML：生成不限运行时长、插电或电池下均可运行的用户级计划任务定义
 */
func taskXML(exe string) (string, error) {
	var buf bytes.Buffer
	if err := xml.EscapeText(&buf, []byte(exe)); err != nil {
		return "", err
	}
	content := fmt.Sprintf(`<?xml version="1.0" encoding="UTF-16"?>
<Task version="1.2" xmlns="http://schemas.microsoft.com/windows/2004/02/mit/task">
  <Principals>
    <Principal id="Author">
      <LogonType>InteractiveToken</LogonType>
      <RunLevel>LeastPrivilege</RunLevel>
    </Principal>
  </Principals>
  <Settings>
    <MultipleInstancesPolicy>IgnoreNew</MultipleInstancesPolicy>
    <DisallowStartIfOnBatteries>false</DisallowStartIfOnBatteries>
    <StopIfGoingOnBatteries>false</StopIfGoingOnBatteries>
    <ExecutionTimeLimit>PT0S</ExecutionTimeLimit>
    <Enabled>true</Enabled>
  </Settings>
  <Triggers>
    <LogonTrigger>
      <Enabled>true</Enabled>
    </LogonTrigger>
  </Triggers>
  <Actions Context="Author">
    <Exec>
      <Command>%s</Command>
      <Arguments>serve</Arguments>
    </Exec>
  </Actions>
</Task>`, buf.String())
	f, err := os.CreateTemp("", "pocketdesk-task-*.xml")
	if err != nil {
		return "", err
	}
	path := f.Name()
	// Windows 计划任务 XML 头部声明为 UTF-16，按 UTF-16LE + BOM 写入以确保中文路径与系统兼容
	var raw bytes.Buffer
	raw.Write([]byte{0xFF, 0xFE})
	for _, r := range utf16.Encode([]rune(content)) {
		_ = binary.Write(&raw, binary.LittleEndian, r)
	}
	if _, err := f.Write(raw.Bytes()); err != nil {
		_ = f.Close()
		_ = os.Remove(path)
		return "", err
	}
	if err := f.Close(); err != nil {
		_ = os.Remove(path)
		return "", err
	}
	return path, nil
}

/**
 * install：创建登录启动的计划任务，并写入「发送到 → PocketDesk」脚本
 */
func install(exe, dataDir string) (string, error) {
	xmlPath, err := taskXML(exe)
	if err == nil {
		defer os.Remove(xmlPath)
		if out, err := run("schtasks", "/Create", "/F", "/TN", "PocketDesk", "/XML", xmlPath); err != nil {
			return "", fmt.Errorf("创建计划任务失败: %s", strings.TrimSpace(string(out)))
		}
	} else {
		tr := fmt.Sprintf(`"%s" serve`, exe)
		if out, err := run("schtasks", "/Create", "/F", "/SC", "ONLOGON", "/RL", "LIMITED", "/TN", "PocketDesk", "/TR", tr); err != nil {
			return "", fmt.Errorf("创建计划任务失败: %s", strings.TrimSpace(string(out)))
		}
	}
	script := fmt.Sprintf("@echo off\r\n\"%s\" send %%*\r\n", exe)
	if err := os.WriteFile(sendToPath(), []byte(script), 0o644); err != nil {
		return "PocketDesk", err
	}
	run("schtasks", "/Run", "/TN", "PocketDesk")
	return "PocketDesk", nil
}

/** uninstall：删除计划任务与发送脚本 */
func uninstall() error {
	run("schtasks", "/Delete", "/F", "/TN", "PocketDesk")
	if err := os.Remove(sendToPath()); err != nil && !os.IsNotExist(err) {
		return err
	}
	return nil
}
