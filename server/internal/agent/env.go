/**
 * 可执行文件查找：补全登录 shell 的 PATH（开机自启时环境变量不全），适配 macOS 与 Windows 常见安装目录，并探测已安装 Agent 的版本。
 */
package agent

import (
	"context"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"sync"
	"time"

	"github.com/ewkzcz/pocketdesk/server/internal/sysenv"
)

/** pathOnce：登录 shell 的 PATH 只取一次 */
var (
	pathOnce  sync.Once
	extraPath string
)

/**
 * loginShellPath：读取登录 shell 的 PATH
 *
 * 处理流程：
 * 1、Windows 直接使用当前用户 PATH
 * 2、其他系统优先取交互登录环境中的 PATH，空时再退回 -l 执行
 */
func loginShellPath() string {
	pathOnce.Do(func() {
		if runtime.GOOS == "windows" {
			return
		}
		for _, kv := range sysenv.Login() {
			if strings.HasPrefix(kv, "PATH=") {
				if v := strings.TrimSpace(strings.TrimPrefix(kv, "PATH=")); v != "" {
					extraPath = v
					return
				}
			}
		}
		ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
		defer cancel()
		out, err := exec.CommandContext(ctx, sysenv.Shell(), "-l", "-c", "printf %s \"$PATH\"").Output()
		if err == nil {
			extraPath = strings.TrimSpace(string(out))
		}
	})
	return extraPath
}

func appendUniqueDirs(dst []string, seen map[string]bool, dirs ...string) []string {
	for _, d := range dirs {
		d = strings.TrimSpace(d)
		if d == "" {
			continue
		}
		clean := filepath.Clean(d)
		key := clean
		if runtime.GOOS == "windows" {
			key = strings.ToLower(clean)
		}
		if seen[key] {
			continue
		}
		seen[key] = true
		dst = append(dst, clean)
	}
	return dst
}

/** extraBinDirs：收集登录环境 PATH 与 macOS / Windows 常见 CLI 安装目录（不写死本机用户名或盘符） */
func extraBinDirs(pathValues ...string) []string {
	var dirs []string
	seen := map[string]bool{}
	for _, pv := range pathValues {
		if pv != "" {
			dirs = appendUniqueDirs(dirs, seen, filepath.SplitList(pv)...)
		}
	}
	for _, envPath := range []string{os.Getenv("PATH"), loginShellPath()} {
		if envPath != "" {
			dirs = appendUniqueDirs(dirs, seen, filepath.SplitList(envPath)...)
		}
	}

	home, _ := os.UserHomeDir()
	if home != "" {
		dirs = appendUniqueDirs(dirs, seen,
			filepath.Join(home, ".local", "bin"),
			filepath.Join(home, ".npm-global", "bin"),
			filepath.Join(home, ".bun", "bin"),
			filepath.Join(home, ".volta", "bin"),
			filepath.Join(home, ".asdf", "shims"),
			filepath.Join(home, ".local", "share", "mise", "shims"),
			filepath.Join(home, ".local", "share", "pnpm"),
			filepath.Join(home, ".dsh", "bin"),
			filepath.Join(home, ".antigravity", "bin"),
			filepath.Join(home, ".antigravity", "antigravity", "bin"),
			filepath.Join(home, ".gemini", "antigravity", "bin"),
		)
	}
	for _, k := range []string{"PNPM_HOME", "NPM_CONFIG_PREFIX", "VOLTA_HOME", "NVM_BIN"} {
		if v := os.Getenv(k); v != "" {
			dirs = appendUniqueDirs(dirs, seen, v, filepath.Join(v, "bin"))
		}
	}

	if runtime.GOOS == "windows" {
		if appData := os.Getenv("APPDATA"); appData != "" {
			dirs = appendUniqueDirs(dirs, seen,
				filepath.Join(appData, "npm"),
				filepath.Join(appData, "Antigravity", "bin"),
				filepath.Join(appData, "dsh", "bin"),
			)
			if matches, err := filepath.Glob(filepath.Join(appData, "nvm", "v*")); err == nil {
				dirs = appendUniqueDirs(dirs, seen, matches...)
			}
		}
		if localAppData := os.Getenv("LOCALAPPDATA"); localAppData != "" {
			dirs = appendUniqueDirs(dirs, seen,
				filepath.Join(localAppData, "agy", "bin"),
				filepath.Join(localAppData, "pnpm"),
				filepath.Join(localAppData, "Programs", "Antigravity", "bin"),
				filepath.Join(localAppData, "Programs", "antigravity"),
				filepath.Join(localAppData, "Programs", "dsh"),
				filepath.Join(localAppData, "dsh", "bin"),
				filepath.Join(localAppData, "Microsoft", "WinGet", "Links"),
				filepath.Join(localAppData, "Volta", "bin"),
			)
		}
		for _, k := range []string{"NVM_SYMLINK", "NVM_HOME", "FNM_DIR"} {
			if v := os.Getenv(k); v != "" {
				dirs = appendUniqueDirs(dirs, seen, v, filepath.Join(v, "aliases", "default"))
			}
		}
		if home != "" {
			dirs = appendUniqueDirs(dirs, seen, filepath.Join(home, "scoop", "shims"))
		}
		for _, pf := range []string{os.Getenv("ProgramFiles"), os.Getenv("ProgramFiles(x86)")} {
			if pf != "" {
				dirs = appendUniqueDirs(dirs, seen, filepath.Join(pf, "nodejs"))
			}
		}
		return dirs
	}

	dirs = appendUniqueDirs(dirs, seen, "/opt/homebrew/bin", "/opt/homebrew/sbin", "/usr/local/bin")
	if home != "" {
		dirs = appendUniqueDirs(dirs, seen,
			filepath.Join(home, "Library", "pnpm"),
			filepath.Join(home, "Library", "Application Support", "Antigravity", "bin"),
		)
		for _, pattern := range []string{
			filepath.Join(home, ".nvm", "versions", "node", "*", "bin"),
			filepath.Join(home, ".local", "share", "fnm", "aliases", "*", "bin"),
			filepath.Join(home, "Library", "Application Support", "fnm", "aliases", "*", "bin"),
		} {
			if matches, err := filepath.Glob(pattern); err == nil {
				dirs = appendUniqueDirs(dirs, seen, matches...)
			}
		}
	}
	return dirs
}

func isExecutableFile(p string) bool {
	info, err := os.Stat(p)
	if err != nil || info.IsDir() {
		return false
	}
	if runtime.GOOS == "windows" {
		return true
	}
	return info.Mode()&0o111 != 0
}

/** LookPath：先查当前 PATH，再查登录 shell 的 PATH 与常见安装位置（支持 macOS 与 Windows） */
func LookPath(name string) (string, error) {
	if p, err := exec.LookPath(name); err == nil {
		return p, nil
	}
	if filepath.IsAbs(name) {
		return exec.LookPath(name)
	}
	exts := []string{""}
	if runtime.GOOS == "windows" {
		exts = []string{".exe", ".cmd", ".bat", ""}
	}
	for _, d := range extraBinDirs() {
		for _, ext := range exts {
			p := filepath.Join(d, name+ext)
			if isExecutableFile(p) {
				return p, nil
			}
		}
	}
	return "", exec.ErrNotFound
}

/** MergedPath：合并交互登录环境、当前进程与常见安装目录的 PATH */
func MergedPath(extra ...string) string {
	return strings.Join(extraBinDirs(extra...), string(os.PathListSeparator))
}

/** EnvPath：给子进程补全 PATH（包含登录 shell 与常见工具安装目录） */
func EnvPath() []string {
	if p := MergedPath(); p != "" {
		return []string{"PATH=" + p}
	}
	return nil
}

/** WithToolPath：在保留基础环境变量的同时合并单一 PATH，避免重复 PATH 键相互覆盖 */
func WithToolPath(base []string, extra []string) []string {
	out := make([]string, 0, len(base)+len(extra)+1)
	var pathVals []string
	collect := func(kv string) bool {
		k, v, ok := strings.Cut(kv, "=")
		if !ok {
			return false
		}
		if (runtime.GOOS == "windows" && strings.EqualFold(k, "PATH")) || k == "PATH" {
			pathVals = append(pathVals, v)
			return true
		}
		out = append(out, kv)
		return false
	}
	for _, kv := range base {
		collect(kv)
	}
	for _, kv := range extra {
		collect(kv)
	}
	if merged := MergedPath(pathVals...); merged != "" {
		out = append(out, "PATH="+merged)
	}
	return out
}

/** Installed：一个已安装 Agent 的信息 */
type Installed struct {
	Kind      string `json:"kind"`
	Label     string `json:"label"`
	Installed bool   `json:"installed"`
	Version   string `json:"version"`
}

/**
 * Detect：并行探测各 Agent 是否安装及版本
 *
 * 处理流程：
 * 1、按配置的命令名查找可执行文件
 * 2、执行 --version，取第一行，5 秒超时
 */
func Detect(commands map[string][]string) []Installed {
	out := make([]Installed, len(Kinds))
	var wg sync.WaitGroup
	for i, k := range Kinds {
		wg.Add(1)
		go func(i int, k string) {
			defer wg.Done()
			info := Installed{Kind: k, Label: Label(k)}
			argv := commands[k]
			if len(argv) == 0 {
				out[i] = info
				return
			}
			// 1、查找
			p, err := LookPath(argv[0])
			if err != nil {
				out[i] = info
				return
			}
			info.Installed = true
			// 2、版本
			ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
			defer cancel()
			cmd := commandContext(ctx, p, "--version")
			setHiddenAttr(cmd)
			cmd.Env = WithToolPath(sysenv.Login(), nil)
			if b, err := cmd.Output(); err == nil {
				info.Version = strings.TrimSpace(strings.SplitN(strings.TrimSpace(string(b)), "\n", 2)[0])
			}
			out[i] = info
		}(i, k)
	}
	wg.Wait()
	return out
}
