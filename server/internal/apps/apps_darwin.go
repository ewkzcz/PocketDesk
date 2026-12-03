//go:build darwin

/**
 * macOS 软件检索：扫描应用程序目录下的 .app，用系统打开方式启动。
 */
package apps

import (
	"os"
	"os/exec"
	"path/filepath"
	"sort"
	"strings"
)

/** scan：扫描常见应用目录，最多两层子目录 */
func scan() []App {
	home, _ := os.UserHomeDir()
	roots := []string{"/Applications", "/System/Applications", "/Applications/Utilities", "/System/Applications/Utilities"}
	if home != "" {
		roots = append(roots, filepath.Join(home, "Applications"))
	}
	seen := make(map[string]bool)
	out := make([]App, 0, 128)
	for _, root := range roots {
		entries, err := os.ReadDir(root)
		if err != nil {
			continue
		}
		for _, e := range entries {
			full := filepath.Join(root, e.Name())
			if strings.HasSuffix(e.Name(), ".app") {
				if isAppDir(full) {
					addApp(&out, seen, full, strings.TrimSuffix(e.Name(), ".app"))
				}
				continue
			}
			if !e.IsDir() {
				continue
			}
			subs, err := os.ReadDir(full)
			if err != nil {
				continue
			}
			for _, s := range subs {
				sub := filepath.Join(full, s.Name())
				if strings.HasSuffix(s.Name(), ".app") && isAppDir(sub) {
					addApp(&out, seen, sub, strings.TrimSuffix(s.Name(), ".app"))
				}
			}
		}
	}
	sort.Slice(out, func(i, j int) bool { return strings.ToLower(out[i].Name) < strings.ToLower(out[j].Name) })
	return out
}

/** isAppDir：跟随软链接判断是不是应用包 */
func isAppDir(full string) bool {
	st, err := os.Stat(full)
	return err == nil && st.IsDir()
}

func addApp(out *[]App, seen map[string]bool, path, name string) {
	if seen[path] || len(*out) > 3000 {
		return
	}
	seen[path] = true
	*out = append(*out, App{Name: name, Path: path})
}

/** launch：用系统默认方式打开应用 */
func launch(path string) error {
	return exec.Command("open", path).Start()
}
