/**
 * 服务端配置：负责数据目录定位、配置文件读写与默认值填充。
 */
package config

import (
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"sync"
)

/** Features：可单独开关的功能 */
type Features struct {
	Agents         bool `json:"agents"`
	Terminal       bool `json:"terminal"`
	FileEdit       bool `json:"fileEdit"`
	RemoteControl  bool `json:"remoteControl"`
	BlockDangerous bool `json:"blockDangerous"`
}

/** Transfer：传输相关设置 */
type Transfer struct {
	InboxDir         string `json:"inboxDir"`
	UploadExpireDays int    `json:"uploadExpireDays"`
}

/** Notify：后台推送设置 */
type Notify struct {
	Kind  string `json:"kind"`
	URL   string `json:"url"`
	Topic string `json:"topic"`
}

/** Config：服务端全部可持久化配置 */
const (
	DocumentCompletions = "chat_completions"
	DocumentResponses   = "responses"
	DocumentMessages    = "messages"
	// DefaultContextTurns：每次请求默认携带的历史问答轮数
	DefaultContextTurns = 20
	// MaxContextTurns：上下文轮数上限，避免一次请求带入过多历史
	MaxContextTurns = 100
)

/** DocumentPromptPreset：文档 AI 的自定义系统提示词预设 */
type DocumentPromptPreset struct {
	ID     string `json:"id"`
	Name   string `json:"name"`
	Prompt string `json:"prompt"`
}

/** AnnotationMode：AI 增强阅读侧重模式 */
type AnnotationMode struct {
	ID      string `json:"id"`
	Name    string `json:"name"`
	Prompt  string `json:"prompt"`
	BuiltIn bool   `json:"builtIn,omitempty"`
}

/** AnnotationConfig：AI 增强阅读设置 */
type AnnotationConfig struct {
	AutoOnFirstOpen    bool             `json:"autoOnFirstOpen"`
	ExplainOnDoubleTap bool             `json:"explainOnDoubleTap"`
	Density            string           `json:"density,omitempty"`
	ActiveModeID       string           `json:"activeModeId,omitempty"`
	Modes              []AnnotationMode `json:"modes,omitempty"`
}

/** DefaultAnnotationModes：内置 AI 增强阅读侧重模式 */
func DefaultAnnotationModes() []AnnotationMode {
	return []AnnotationMode{
		{
			ID:      "terms",
			Name:    "专有名词精解",
			BuiltIn: true,
			Prompt:  "聚焦陌生专有名词、技术缩写、核心术语、协议、寄存器、函数名与关键概念；不要对章节标题或整段大意做空泛总结。每个锚点只取文档中精确出现的名词或短词本体（2～24字），围绕它优先问「是什么？」，再结合「为什么？」「怎么工作？」「在本文/本实验里有什么用？」组合成 1～3 个连贯问题（可含多个问号，不要拆成多个词条）。作答尽量用无序列表「- **关键词**：内容」，内容涉及多个方面时可用「##### **小标题**」分成多组无序列表（不必限制在单个列表内），讲清概念、原理、作用或易错点。",
		},
		{
			ID:      "deep",
			Name:    "重难点深挖",
			BuiltIn: true,
			Prompt:  "聚焦文档中最容易混淆的底层原理、隐含前置知识、状态流转、时序约束、边界条件与常见工程误区，跳过显而易见的常识性描述。每个锚点精准落在关键机制、重要参数、协议字段、关键函数或核心断言上，围绕「为什么这样设计？」「如果不这样处理会怎样？」「和相近机制有什么本质区别？」提 1～3 个有深度的连贯问题。作答尽量用无序列表「- **关键词**：内容」，内容较多时可用「##### **小标题**」（如「##### **核心机制**」「##### **易错点**」）分成多组列表，把因果关系与避坑点讲透。",
		},
		{
			ID:      "interview",
			Name:    "面试考纲提炼",
			BuiltIn: true,
			Prompt:  "围绕技术面试高频考点、核心概念辨析、关键参数阈值、性能复杂度与架构取舍进行深度提炼；避免脱离正文泛泛背八股文。锚点定位高频必考术语、核心组件、关键算法或系统指标上，提问紧扣「底层怎么实现？」「适用什么场景？」「和同类方案对比优缺点是什么？」等 1～3 个面试追问。作答尽量用无序列表「- **关键词**：内容」，按考点维度可用「##### **小标题**」（如「##### **实现原理**」「##### **方案对比**」「##### **高频追问**」）分成多组列表，直击得分要点。",
		},
		{
			ID:      "beginner",
			Name:    "通俗入门拆解",
			BuiltIn: true,
			Prompt:  "面向零基础或跨领域读者，扫清晦涩概念、公式与工程黑话带来的阅读门槛；把抽象术语转成日常大白话与生活化类比，严禁再用更生僻的术语去解释术语。锚点优先选最让人卡壳的缩写词、行话或核心步骤名，围绕「用人话讲这是啥？」「就像生活里的什么？」「在这里具体干嘛用的？」提 1～3 个接地气的问题。作答尽量用无序列表「- **关键词**：内容」，可按需要用「##### **小标题**」分成多组列表（如「##### **一句话人话**」「##### **生活类比**」「##### **实际作用**」），让人一眼看懂。",
		},
	}
}

/** DefaultAnnotationConfig：默认 AI 增强阅读配置 */
func DefaultAnnotationConfig() AnnotationConfig {
	return AnnotationConfig{
		AutoOnFirstOpen:    false,
		ExplainOnDoubleTap: true,
		Density:            "high",
		ActiveModeID:       "terms",
		Modes:              DefaultAnnotationModes(),
	}
}

/** NormalizeAnnotationConfig：补全缺省字段与密度档位 */
func NormalizeAnnotationConfig(a AnnotationConfig) AnnotationConfig {
	if a.Density == "" && len(a.Modes) == 0 && a.ActiveModeID == "" && !a.AutoOnFirstOpen && !a.ExplainOnDoubleTap {
		return DefaultAnnotationConfig()
	}
	switch a.Density {
	case "low", "medium", "high":
	default:
		a.Density = "high"
	}
	if len(a.Modes) == 0 {
		a.Modes = DefaultAnnotationModes()
	}
	// 旧版未改动的内置默认提示词自动升级为新版详细提示词与无序列表格式规范
	defaults := DefaultAnnotationModes()
	defaultByID := make(map[string]string, len(defaults))
	for _, dm := range defaults {
		defaultByID[dm.ID] = dm.Prompt
	}
	legacyExact := map[string][]string{
		"terms": {
			"聚焦陌生专有名词、技术缩写、核心术语、协议、寄存器、函数名与关键概念；不要对章节标题或整段大意做空泛总结。每个锚点只取文档中精确出现的名词或短词本体（2～24字），围绕它优先问「是什么？」，再结合「为什么？」「怎么工作？」「在本文/本实验里有什么用？」组合成 1～3 个连贯问题（可含多个问号，不要拆成多个词条）。作答尽量使用无序列表「- **关键词**：内容」分条呈现（2～4条，每条简明扼要），如「- **核心概念**：...」「- **作用原理**：...」「- **文档用途**：...」。",
		},
		"deep": {
			"聚焦容易混淆的底层原理、隐含前置知识、时序约束与常见误区，结合上下文解释为什么这样设计。",
			"聚焦文档中最容易混淆的底层原理、隐含前置知识、状态流转、时序约束、边界条件与常见工程误区，跳过显而易见的常识性描述。每个锚点精准落在关键机制、重要参数、协议字段、关键函数或核心断言上，围绕「为什么这样设计？」「如果不这样处理会怎样？」「和相近机制有什么本质区别？」提 1～3 个有深度的连贯问题。作答必须尽量使用无序列表「- **关键词**：内容」分条拆解（2～4条），例如「- **设计动机**：...」「- **核心机制**：...」「- **避坑边界**：...」，结合上下文把因果关系讲透。",
		},
		"interview": {
			"围绕核心知识点提炼高频面试核心问答、关键参数边界与实现对比，直击得分要点。",
			"围绕技术面试高频考点、核心概念辨析、关键参数阈值、性能复杂度与架构取舍进行深度提炼；避免脱离正文泛泛背八股文。锚点定位高频必考术语、核心组件、关键算法或系统指标上，提问紧扣「底层怎么实现？」「适用什么场景？」「和同类方案对比优缺点是什么？」等 1～3 个面试追问。作答必须尽量使用无序列表「- **关键词**：内容」分条输出（2～4条），例如「- **考点结论**：...」「- **实现原理**：...」「- **方案对比**：...」「- **面试加分**：...」，直击得分要点。",
		},
		"beginner": {
			"把晦涩概念与工程黑话转成生活化类比与直观解释，扫清零基础阅读障碍。",
			"面向零基础或跨领域读者，扫清晦涩概念、公式与工程黑话带来的阅读门槛；把抽象术语转成日常大白话与生活化类比，严禁再用更生僻的术语去解释术语。锚点优先选最让人卡壳的缩写词、行话或核心步骤名，围绕「用人话讲这是啥？」「就像生活里的什么？」「在这里具体干嘛用的？」提 1～3 个接地气的问题。作答必须尽量使用无序列表「- **关键词**：内容」分条说清（2～4条），例如「- **一句话人话**：...」「- **生活类比**：...」「- **实际作用**：...」，让人一眼看懂。",
		},
	}
	for i := range a.Modes {
		id := a.Modes[i].ID
		p := strings.TrimSpace(a.Modes[i].Prompt)
		if id == "terms" && strings.HasPrefix(p, "聚焦陌生专有名词、技术缩写、核心术语、协议、寄存器、函数名与关键概念") && !strings.Contains(p, "- **关键词**") {
			a.Modes[i].Prompt = defaultByID[id]
			continue
		}
		for _, old := range legacyExact[id] {
			if p == old {
				a.Modes[i].Prompt = defaultByID[id]
				break
			}
		}
	}
	if a.ActiveModeID == "" {
		a.ActiveModeID = a.Modes[0].ID
	} else {
		found := false
		for _, m := range a.Modes {
			if m.ID == a.ActiveModeID {
				found = true
				break
			}
		}
		if !found {
			a.ActiveModeID = a.Modes[0].ID
		}
	}
	return a
}

/** AssistantSync：文件传输助手跨设备同步设置 */
type AssistantSync struct {
	// Receive：是否接收其他电脑发来的文件
	Receive bool `json:"receive"`
	// AutoSmall：是否自动接收小于 10MB 的文件
	AutoSmall bool `json:"autoSmall"`
}

type DocumentAI struct {
	Endpoint   string `json:"endpoint"`
	Model      string `json:"model"`
	Format     string `json:"format,omitempty"`
	Key        string `json:"key,omitempty"`
	BearerAuth bool   `json:"bearerAuth,omitempty"`
	// ContextTurns：文档问答和纯 AI 对话每次请求携带的历史问答轮数
	ContextTurns int `json:"contextTurns,omitempty"`
	// SystemPrompt：文档问答的默认系统提示词（留空时使用内置学习探索提示词）
	SystemPrompt string `json:"systemPrompt,omitempty"`
	// PromptPresets：用户自定义的文档 AI 系统提示词预设列表
	PromptPresets []DocumentPromptPreset `json:"promptPresets,omitempty"`
	// Annotation：AI 增强阅读（批注）设置
	Annotation AnnotationConfig `json:"annotation,omitempty"`
}

func (c DocumentAI) APIFormat() string {
	if c.Format == "" {
		return DocumentCompletions
	}
	return c.Format
}

type Config struct {
	DocumentAI DocumentAI `json:"documentAI"`
	HostName   string     `json:"hostName"`
	Port       int        `json:"port"`
	AdminPort  int        `json:"adminPort"`
	Features   Features   `json:"features"`
	Transfer   Transfer   `json:"transfer"`
	// AssistantSync：文件传输助手与其他电脑互相同步的设置
	AssistantSync AssistantSync `json:"assistantSync"`
	// DefaultWorkspace：默认工作目录，新建会话、终端时默认从这里开始
	DefaultWorkspace  string              `json:"defaultWorkspace"`
	Notify            Notify              `json:"notify"`
	Agents            map[string][]string `json:"agents"`
	Models            map[string][]string `json:"models"`
	AutoApprove       map[string]bool     `json:"autoApprove"`
	TerminalIdleHours int                 `json:"terminalIdleHours"`
}

/** DefaultAutoApprove：各 Agent 新建会话的默认权限模式（默认完全权限免审批，可在 AI 身份设置中关闭） */
func DefaultAutoApprove() map[string]bool {
	return map[string]bool{
		"claude": true,
		"codex":  true,
		"pi":     true,
		"dsh":    true,
		"agy":    true,
	}
}

/** DefaultModels：/model 指令弹出的可选模型，可在配置文件中改写；留空的由电脑端向 Agent 实时查询 */
func DefaultModels() map[string][]string {
	return map[string][]string{
		"claude": {"sonnet", "opus", "haiku"},
		"codex":  {},
		"pi":     {},
		"dsh":    {},
		"agy":    {},
	}
}

/** DefaultAgents：各 Agent 的默认启动命令，可在配置文件中改写 */
func DefaultAgents() map[string][]string {
	return map[string][]string{
		"claude": {"claude"},
		"codex":  {"codex"},
		"pi":     {"pi"},
		"dsh":    {"dsh", "--profile", "acp"},
		"agy":    {"agy", "acp"},
	}
}

/** Store：带锁的配置存取器，修改后立即写回磁盘 */
type Store struct {
	mu   sync.RWMutex
	path string
	cfg  Config
}

/**
 * 默认数据目录
 *
 * 处理流程：
 * 1、优先读取环境变量 POCKETDESK_HOME
 * 2、Windows 使用 %APPDATA%\PocketDesk
 * 3、其他系统使用 ~/PocketDesk/data
 */
func DefaultDataDir() (string, error) {
	// 1、环境变量覆盖，便于测试和便携部署
	if v := os.Getenv("POCKETDESK_HOME"); v != "" {
		return v, nil
	}
	// 2、Windows 放在漫游应用数据目录
	if runtime.GOOS == "windows" {
		if appData := os.Getenv("APPDATA"); appData != "" {
			return filepath.Join(appData, "PocketDesk"), nil
		}
	}
	// 3、其他系统放在用户主目录
	home, err := os.UserHomeDir()
	if err != nil {
		return "", fmt.Errorf("定位用户主目录失败: %w", err)
	}
	return filepath.Join(home, "PocketDesk", "data"), nil
}

/** baseDir：PocketDesk 文件夹，Windows 放在自带的「文档」下；macOS 的「文稿」受系统保护，放在用户主目录下 */
func baseDir(home string) string {
	if runtime.GOOS == "windows" {
		return filepath.Join(home, "Documents", "PocketDesk")
	}
	return filepath.Join(home, "PocketDesk")
}

/**
 * 默认配置
 *
 * 处理流程：
 * 1、取主机名作为电脑名称
 * 2、默认工作目录放在 PocketDesk 文件夹下，两端互传的文件存到默认工作目录的日期文件夹
 * 3、终端默认关闭，Agent 与文件编辑默认开启
 */
func Default() Config {
	// 1、电脑名称取系统主机名
	name, err := os.Hostname()
	if err != nil || name == "" {
		name = "PocketDesk"
	}
	// 2、收发目录
	home, _ := os.UserHomeDir()
	base := baseDir(home)
	// 3、组装默认值
	return Config{
		HostName:  name,
		Port:      8443,
		AdminPort: 8444,
		Features:  Features{Agents: true, Terminal: false, FileEdit: true, RemoteControl: false, BlockDangerous: true},
		Transfer: Transfer{
			InboxDir:         filepath.Join(base, "Workspace"),
			UploadExpireDays: 7,
		},
		AssistantSync:     AssistantSync{Receive: true},
		DefaultWorkspace:  filepath.Join(base, "Workspace"),
		Agents:            DefaultAgents(),
		Models:            DefaultModels(),
		AutoApprove:       DefaultAutoApprove(),
		TerminalIdleHours: 24,
	}
}

/**
 * 打开配置文件，不存在时写入默认配置
 *
 * 处理流程：
 * 1、确保目录存在
 * 2、读取已有文件并在默认值基础上覆盖
 * 3、补齐非法或缺失的字段后写回
 */
func Open(path string) (*Store, error) {
	// 1、目录
	if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
		return nil, fmt.Errorf("创建配置目录失败: %w", err)
	}
	s := &Store{path: path, cfg: Default()}
	// 2、读取已有配置
	raw, err := os.ReadFile(path)
	switch {
	case err == nil:
		if err := json.Unmarshal(raw, &s.cfg); err != nil {
			return nil, fmt.Errorf("解析配置文件失败: %w", err)
		}
	case errors.Is(err, os.ErrNotExist):
	default:
		return nil, fmt.Errorf("读取配置文件失败: %w", err)
	}
	// 3、兜底并写回
	s.cfg = normalize(s.cfg)
	if err := s.save(); err != nil {
		return nil, err
	}
	return s, nil
}

/** moveLegacyDirs：仍在使用旧版默认位置（用户主目录/PocketDesk 下）的目录改到新的默认位置，旧的收件目录改为默认工作目录，用户自己选的目录不动 */
func moveLegacyDirs(c, d Config) Config {
	home, err := os.UserHomeDir()
	if err != nil {
		return c
	}
	old := filepath.Join(home, "PocketDesk")
	same := func(p, name string) bool { return filepath.Clean(p) == filepath.Join(old, name) }
	if same(c.DefaultWorkspace, "Workspace") {
		c.DefaultWorkspace = d.DefaultWorkspace
	}
	if same(c.Transfer.InboxDir, "Inbox") {
		c.Transfer.InboxDir = c.DefaultWorkspace
	}
	return c
}

/** normalize：把非法取值替换为默认值 */
func normalize(c Config) Config {
	d := Default()
	if c.HostName == "" {
		c.HostName = d.HostName
	}
	if c.Port <= 0 || c.Port > 65535 {
		c.Port = d.Port
	}
	if c.AdminPort <= 0 || c.AdminPort > 65535 || c.AdminPort == c.Port {
		c.AdminPort = d.AdminPort
	}
	if c.Transfer.InboxDir == "" {
		c.Transfer.InboxDir = d.Transfer.InboxDir
	}
	if c.Transfer.UploadExpireDays <= 0 {
		c.Transfer.UploadExpireDays = d.Transfer.UploadExpireDays
	}
	if c.TerminalIdleHours <= 0 {
		c.TerminalIdleHours = d.TerminalIdleHours
	}
	if c.DocumentAI.ContextTurns <= 0 {
		c.DocumentAI.ContextTurns = DefaultContextTurns
	}
	if c.DocumentAI.ContextTurns > MaxContextTurns {
		c.DocumentAI.ContextTurns = MaxContextTurns
	}
	c.DocumentAI.Annotation = NormalizeAnnotationConfig(c.DocumentAI.Annotation)
	if c.DefaultWorkspace == "" {
		c.DefaultWorkspace = d.DefaultWorkspace
	}
	c = moveLegacyDirs(c, d)
	if c.Agents == nil {
		c.Agents = map[string][]string{}
	}
	for k, v := range d.Agents {
		if len(c.Agents[k]) == 0 {
			c.Agents[k] = v
		}
	}
	if c.Models == nil {
		c.Models = map[string][]string{}
	}
	for k, v := range d.Models {
		if _, ok := c.Models[k]; !ok {
			c.Models[k] = v
		}
	}
	if c.AutoApprove == nil {
		c.AutoApprove = map[string]bool{}
	}
	for k, v := range d.AutoApprove {
		if _, ok := c.AutoApprove[k]; !ok {
			c.AutoApprove[k] = v
		}
	}
	if c.Notify.Kind != "ntfy" && c.Notify.Kind != "bark" {
		c.Notify.Kind = ""
	}
	return c
}

/** Get：返回配置快照 */
func (s *Store) Get() Config {
	s.mu.RLock()
	defer s.mu.RUnlock()
	return clone(s.cfg)
}

/** clone：深拷贝配置中的引用类型，避免调用方修改共享数据 */
func clone(c Config) Config {
	agents := make(map[string][]string, len(c.Agents))
	for k, v := range c.Agents {
		agents[k] = append([]string(nil), v...)
	}
	c.Agents = agents
	models := make(map[string][]string, len(c.Models))
	for k, v := range c.Models {
		models[k] = append([]string{}, v...)
	}
	c.Models = models
	auto := make(map[string]bool, len(c.AutoApprove))
	for k, v := range c.AutoApprove {
		auto[k] = v
	}
	c.AutoApprove = auto
	return c
}

/**
 * Update：在锁内修改配置并落盘
 *
 * 处理流程：
 * 1、复制当前配置交给回调修改
 * 2、规范化后原子写回磁盘
 */
func (s *Store) Update(fn func(*Config)) (Config, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	// 1、修改副本
	next := clone(s.cfg)
	fn(&next)
	// 2、规范化并落盘，失败时保留旧值
	prev := s.cfg
	s.cfg = normalize(next)
	if err := s.save(); err != nil {
		s.cfg = prev
		return prev, err
	}
	return clone(s.cfg), nil
}

/** save：先写临时文件再改名，避免写一半损坏 */
func (s *Store) save() error {
	raw, err := json.MarshalIndent(s.cfg, "", "  ")
	if err != nil {
		return err
	}
	tmp := s.path + ".tmp"
	if err := os.WriteFile(tmp, raw, 0o600); err != nil {
		return fmt.Errorf("写入配置失败: %w", err)
	}
	if err := os.Rename(tmp, s.path); err != nil {
		return fmt.Errorf("替换配置失败: %w", err)
	}
	return nil
}
