//go:build windows

package agent

import (
	"os"
	"path/filepath"
	"testing"
)

func TestResolveBatchCommand(t *testing.T) {
	dir := t.TempDir()
	claudeExe := filepath.Join(dir, "node_modules", "@anthropic-ai", "claude-code", "bin", "claude.exe")
	if err := os.MkdirAll(filepath.Dir(claudeExe), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(claudeExe, []byte("exe"), 0o644); err != nil {
		t.Fatal(err)
	}
	claudeCmd := filepath.Join(dir, "claude.cmd")
	if err := os.WriteFile(claudeCmd, []byte("@ECHO off\r\n\"%dp0%\\node_modules\\@anthropic-ai\\claude-code\\bin\\claude.exe\"   %*\r\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	exe, argv := resolveBatchCommand(claudeCmd, []string{"-p", `{"a":"b"}`})
	if exe != claudeExe || len(argv) != 2 || argv[1] != `{"a":"b"}` {
		t.Fatalf("claude.cmd 解析错误: exe=%s argv=%v", exe, argv)
	}

	nodeExe := filepath.Join(dir, "node.exe")
	if err := os.WriteFile(nodeExe, []byte("node"), 0o644); err != nil {
		t.Fatal(err)
	}
	codexJs := filepath.Join(dir, "node_modules", "@openai", "codex", "bin", "codex.js")
	if err := os.MkdirAll(filepath.Dir(codexJs), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(codexJs, []byte("// js"), 0o644); err != nil {
		t.Fatal(err)
	}
	codexCmd := filepath.Join(dir, "codex.cmd")
	if err := os.WriteFile(codexCmd, []byte("\"%_prog%\"  \"%dp0%\\node_modules\\@openai\\codex\\bin\\codex.js\" %*\r\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	exe, argv = resolveBatchCommand(codexCmd, []string{"exec", "--json"})
	if exe != nodeExe || len(argv) != 3 || argv[0] != codexJs || argv[1] != "exec" {
		t.Fatalf("codex.cmd 解析错误: exe=%s argv=%v", exe, argv)
	}
}
