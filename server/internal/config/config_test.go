/**
 * 配置模块单元测试。
 */
package config

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestOpenWritesDefaults(t *testing.T) {
	p := filepath.Join(t.TempDir(), "sub", "config.json")
	s, err := Open(p)
	if err != nil {
		t.Fatal(err)
	}
	c := s.Get()
	if c.Port != 8443 || c.Features.Terminal || !c.Features.Agents {
		t.Fatalf("默认值异常: %+v", c)
	}
	if _, err := os.Stat(p); err != nil {
		t.Fatal("默认配置未落盘")
	}
}

func TestContextTurnsDefaultAndClamp(t *testing.T) {
	p := filepath.Join(t.TempDir(), "config.json")
	s, err := Open(p)
	if err != nil {
		t.Fatal(err)
	}
	if got := s.Get().DocumentAI.ContextTurns; got != DefaultContextTurns {
		t.Fatalf("默认上下文轮数 = %d, want %d", got, DefaultContextTurns)
	}
	if _, err := s.Update(func(c *Config) { c.DocumentAI.ContextTurns = MaxContextTurns + 1 }); err != nil {
		t.Fatal(err)
	}
	if got := s.Get().DocumentAI.ContextTurns; got != MaxContextTurns {
		t.Fatalf("超限上下文轮数 = %d, want %d", got, MaxContextTurns)
	}
	if _, err := s.Update(func(c *Config) { c.DocumentAI.ContextTurns = -3 }); err != nil {
		t.Fatal(err)
	}
	if got := s.Get().DocumentAI.ContextTurns; got != DefaultContextTurns {
		t.Fatalf("非法上下文轮数 = %d, want %d", got, DefaultContextTurns)
	}
}

func TestUpdatePersistsAndNormalizes(t *testing.T) {
	p := filepath.Join(t.TempDir(), "config.json")
	s, _ := Open(p)
	if _, err := s.Update(func(c *Config) {
		c.Features.Terminal = true
		c.Port = -1
	}); err != nil {
		t.Fatal(err)
	}
	s2, err := Open(p)
	if err != nil {
		t.Fatal(err)
	}
	c := s2.Get()
	if !c.Features.Terminal || c.Port != 8443 {
		t.Fatalf("重新加载后异常: %+v", c)
	}
}

func TestOpenRejectsBrokenFile(t *testing.T) {
	p := filepath.Join(t.TempDir(), "config.json")
	os.WriteFile(p, []byte("{broken"), 0o600)
	if _, err := Open(p); err == nil {
		t.Fatal("损坏的配置应报错")
	}
}

func TestDefaultDataDirEnv(t *testing.T) {
	t.Setenv("POCKETDESK_HOME", "/tmp/pdx")
	d, err := DefaultDataDir()
	if err != nil || d != "/tmp/pdx" {
		t.Fatalf("环境变量未生效: %s %v", d, err)
	}
}

func TestAgentsDefaultsFilled(t *testing.T) {
	p := filepath.Join(t.TempDir(), "config.json")
	os.WriteFile(p, []byte(`{"agents":{"dsh":["deepseek","--acp"]},"notify":{"kind":"weird"}}`), 0o600)
	s, err := Open(p)
	if err != nil {
		t.Fatal(err)
	}
	c := s.Get()
	if c.Agents["dsh"][0] != "deepseek" || c.Agents["claude"][0] != "claude" {
		t.Fatalf("Agent 命令合并异常: %v", c.Agents)
	}
	if c.Notify.Kind != "" {
		t.Fatal("非法推送类型应清空")
	}
}

func TestDefaultDirs(t *testing.T) {
	home := t.TempDir()
	t.Setenv("HOME", home)
	t.Setenv("USERPROFILE", home)
	base := baseDir(home)
	// 新安装：默认工作目录在 PocketDesk 文件夹下，收件目录就是默认工作目录
	d := Default()
	if d.DefaultWorkspace != filepath.Join(base, "Workspace") || d.Transfer.InboxDir != d.DefaultWorkspace {
		t.Fatalf("默认目录异常: %+v", d)
	}
	// 旧版默认位置改到新位置，旧收件目录改为默认工作目录
	p := filepath.Join(t.TempDir(), "config.json")
	old := filepath.Join(home, "PocketDesk")
	raw := `{"transfer":{"inboxDir":"` + filepath.ToSlash(filepath.Join(old, "Inbox")) + `"},"defaultWorkspace":"` + filepath.ToSlash(filepath.Join(old, "Workspace")) + `"}`
	if err := os.WriteFile(p, []byte(raw), 0o600); err != nil {
		t.Fatal(err)
	}
	s, err := Open(p)
	if err != nil {
		t.Fatal(err)
	}
	c := s.Get()
	if c.Transfer.InboxDir != c.DefaultWorkspace || c.DefaultWorkspace != filepath.Join(base, "Workspace") {
		t.Fatalf("旧目录迁移异常: %+v", c.Transfer)
	}
}

func TestAnnotationModesUpgradeAndCustomPreserved(t *testing.T) {
	defs := DefaultAnnotationModes()
	if len(defs) != 4 {
		t.Fatalf("内置模式数量 = %d, want 4", len(defs))
	}
	for _, m := range defs {
		if !strings.Contains(m.Prompt, "- **关键词**：内容") {
			t.Fatalf("内置模式 %s 缺少无序列表加粗关键词格式要求: %s", m.ID, m.Prompt)
		}
	}

	got := NormalizeAnnotationConfig(AnnotationConfig{
		ActiveModeID: "deep",
		Modes: []AnnotationMode{
			{ID: "terms", Name: "专有名词精解", BuiltIn: true, Prompt: "聚焦陌生专有名词、技术缩写、核心术语、协议、寄存器、函数名与关键概念；不要对章节标题或整段大意做空泛总结。"},
			{ID: "deep", Name: "重难点深挖", BuiltIn: true, Prompt: "聚焦容易混淆的底层原理、隐含前置知识、时序约束与常见误区，结合上下文解释为什么这样设计。"},
			{ID: "interview", Name: "面试考纲提炼", BuiltIn: true, Prompt: "用户自己改过的面试提示词"},
			{ID: "beginner", Name: "通俗入门拆解", BuiltIn: true, Prompt: "把晦涩概念与工程黑话转成生活化类比与直观解释，扫清零基础阅读障碍。"},
		},
	})
	if got.Modes[0].Prompt != defs[0].Prompt {
		t.Fatalf("旧版 terms 未升级: %s", got.Modes[0].Prompt)
	}
	if got.Modes[1].Prompt != defs[1].Prompt {
		t.Fatalf("旧版 deep 未升级: %s", got.Modes[1].Prompt)
	}
	if got.Modes[2].Prompt != "用户自己改过的面试提示词" {
		t.Fatalf("用户自定义提示词不应被覆盖: %s", got.Modes[2].Prompt)
	}
	if got.Modes[3].Prompt != defs[3].Prompt {
		t.Fatalf("旧版 beginner 未升级: %s", got.Modes[3].Prompt)
	}
}
