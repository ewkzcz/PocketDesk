/**
 * 软件检索接口：手机遥控时按名称搜索电脑上的软件并启动。
 */
package httpapi

import (
	"net/http"
	"strconv"

	"github.com/ewkzcz/pocketdesk/server/internal/apps"
)

/** searchApps：按名称搜索电脑上的软件 */
func (s *Server) searchApps(w http.ResponseWriter, r *http.Request) {
	if s.Cfg != nil && !s.Cfg.Get().Features.RemoteControl {
		writeJSON(w, 403, map[string]string{"code": "feature_disabled", "message": "电脑端未开启远程控制功能"})
		return
	}
	limit, _ := strconv.Atoi(r.URL.Query().Get("limit"))
	writeJSON(w, http.StatusOK, map[string]any{"apps": apps.Search(r.URL.Query().Get("q"), limit)})
}

/** openApp：启动选中的软件 */
func (s *Server) openApp(w http.ResponseWriter, r *http.Request) {
	if s.Cfg != nil && !s.Cfg.Get().Features.RemoteControl {
		writeJSON(w, 403, map[string]string{"code": "feature_disabled", "message": "电脑端未开启远程控制功能"})
		return
	}
	var in struct {
		Path string `json:"path"`
	}
	if err := readJSON(r, &in); err != nil {
		writeErr(w, r, err)
		return
	}
	if err := apps.Open(in.Path); err != nil {
		writeJSON(w, 400, map[string]string{"code": "app_open_failed", "message": err.Error()})
		return
	}
	writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
}
