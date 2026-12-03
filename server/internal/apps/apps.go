/**
 * 电脑软件检索：按名称搜索本机已安装的软件，并能按检索结果启动，供手机遥控时快速打开其他软件。
 */
package apps

import (
	"errors"
	"sort"
	"strings"
	"sync"
	"time"
)

/** App：一个可启动的软件 */
type App struct {
	Name string `json:"name"`
	Path string `json:"path"`
}

var (
	mu     sync.Mutex
	cached []App
	at     time.Time
	// scanApps：平台扫描实现，测试时可以替换
	scanApps = scan
)

/** Search：按名称搜索软件，q 为空时按名称顺序列出全部 */
func Search(q string, limit int) []App {
	if limit <= 0 || limit > 100 {
		limit = 50
	}
	all := list()
	key := strings.ToLower(strings.TrimSpace(q))
	if key == "" {
		if len(all) > limit {
			return all[:limit]
		}
		return all
	}
	type hit struct {
		app App
		pos int
	}
	hits := make([]hit, 0, 16)
	for _, a := range all {
		pos := strings.Index(strings.ToLower(a.Name), key)
		if pos < 0 {
			continue
		}
		hits = append(hits, hit{a, pos})
	}
	sort.SliceStable(hits, func(i, j int) bool {
		if (hits[i].pos == 0) != (hits[j].pos == 0) {
			return hits[i].pos == 0
		}
		return hits[i].app.Name < hits[j].app.Name
	})
	out := make([]App, 0, len(hits))
	for _, h := range hits {
		out = append(out, h.app)
		if len(out) >= limit {
			break
		}
	}
	return out
}

/** Open：启动检索到的软件，只接受列表里的路径 */
func Open(path string) error {
	path = strings.TrimSpace(path)
	if path == "" {
		return errors.New("请选择要打开的软件")
	}
	for _, a := range list() {
		if a.Path == path {
			return launch(path)
		}
	}
	return errors.New("未找到该软件")
}

/** list：带一分钟缓存的软件清单 */
func list() []App {
	mu.Lock()
	defer mu.Unlock()
	if time.Since(at) < time.Minute {
		return cached
	}
	cached = scanApps()
	at = time.Now()
	return cached
}

/** reset：测试用，清空缓存 */
func reset() {
	mu.Lock()
	cached, at = nil, time.Time{}
	mu.Unlock()
}
