//go:build windows

/**
 * Windows 软件检索：扫描开始菜单里的快捷方式，用系统默认方式启动。
 */
package apps

import (
	"os"
	"os/exec"
	"path/filepath"
	"sort"
	"strings"
)

/** scan：扫描所有用户的开始菜单与当前用户的开始菜单 */
func scan() []App {
	var roots []string
	if pd := os.Getenv("ProgramData"); pd != "" {
		roots = append(roots, filepath.Join(pd, "Microsoft", "Windows", "Start Menu", "Programs"))
	}
	if ad := os.Getenv("APPDATA"); ad != "" {
		roots = append(roots, filepath.Join(ad, "Microsoft", "Windows", "Start Menu", "Programs"))
	}
	seen := make(map[string]bool)
	out := make([]App, 0, 128)
	for _, root := range roots {
		_ = filepath.WalkDir(root, func(p string, d os.DirEntry, err error) error {
			if err != nil || d.IsDir() {
				return nil
			}
			if !strings.EqualFold(filepath.Ext(p), ".lnk") {
				return nil
			}
			name := strings.TrimSuffix(filepath.Base(p), filepath.Ext(p))
			if strings.Contains(strings.ToLower(name), "uninstall") || seen[p] {
				return nil
			}
			seen[p] = true
			out = append(out, App{Name: name, Path: p})
			if len(out) > 3000 {
				return filepath.SkipAll
			}
			return nil
		})
	}
	sort.Slice(out, func(i, j int) bool { return strings.ToLower(out[i].Name) < strings.ToLower(out[j].Name) })
	return out
}

/** launch：交给系统外壳启动快捷方式 */
func launch(path string) error {
	return exec.Command("cmd", "/c", "start", "", path).Start()
}
