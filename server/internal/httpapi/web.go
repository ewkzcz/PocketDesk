/**
 * 内置网页：桌面端管理页面（面板、配对、设置）与手机浏览器应急网页，以及日志导出接口。
 */
package httpapi

import (
	"bytes"
	"compress/gzip"
	"embed"
	"io/fs"
	"net/http"
	"strings"
	"time"

	"github.com/ewkzcz/pocketdesk/server/internal/logx"
)

//go:embed web
var webFS embed.FS

/** subFS：取内嵌目录 */
func subFS(dir string) http.FileSystem {
	f, err := fs.Sub(webFS, "web/"+dir)
	if err != nil {
		panic(err)
	}
	return http.FS(f)
}

/** compressibleAsset：适合 gzip 的文本资源（字体也压，第一次加载能少传一半） */
func compressibleAsset(p string) bool {
	for _, ext := range []string{".js", ".css", ".svg", ".json", ".html", ".txt", ".ttf", ".map"} {
		if strings.HasSuffix(p, ext) {
			return true
		}
	}
	return false
}

/** gzipWriter：压缩响应体，去掉原来的内容长度 */
type gzipWriter struct {
	http.ResponseWriter
	gz       *gzip.Writer
	wrote    bool
	passthru bool
}

func (g *gzipWriter) WriteHeader(code int) {
	if g.wrote {
		return
	}
	g.wrote = true
	if code == http.StatusOK {
		g.Header().Del("Content-Length")
		g.Header().Set("Content-Encoding", "gzip")
		g.Header().Add("Vary", "Accept-Encoding")
	} else {
		g.passthru = true
	}
	g.ResponseWriter.WriteHeader(code)
}

func (g *gzipWriter) Write(b []byte) (int, error) {
	if !g.wrote {
		g.WriteHeader(http.StatusOK)
	}
	if g.passthru {
		return g.ResponseWriter.Write(b)
	}
	return g.gz.Write(b)
}

/** gzipAssets：静态资源 gzip 压缩，文本脚本和样式首次加载体积约减到三分之一 */
func gzipAssets(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method == http.MethodHead || r.Header.Get("Range") != "" ||
			!strings.Contains(r.Header.Get("Accept-Encoding"), "gzip") || !compressibleAsset(r.URL.Path) {
			next.ServeHTTP(w, r)
			return
		}
		gz := gzip.NewWriter(w)
		gw := &gzipWriter{ResponseWriter: w, gz: gz}
		next.ServeHTTP(gw, r)
		_ = gz.Close()
	})
}

/** staticHandler：根路径返回 index.html，icons.js、mermaid.min.js、头像与终端组件取公共目录，其余按文件名返回 */
func staticHandler(dir, prefix string) http.Handler {
	files := http.StripPrefix(prefix, http.FileServer(subFS(dir)))
	common := http.StripPrefix(prefix, http.FileServer(subFS("common")))
	return gzipAssets(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("X-Content-Type-Options", "nosniff")
		w.Header().Set("Referrer-Policy", "no-referrer")
		// 字体、图标等大文件缓存一周，避免每次打开面板都重新下载；业务脚本、样式与页面不缓存，确保升级后立即生效
		switch {
		case strings.Contains(r.URL.Path, "/fonts/"), strings.Contains(r.URL.Path, "/avatars/"), strings.Contains(r.URL.Path, "/xterm/"):
			w.Header().Set("Cache-Control", "public, max-age=604800")
		case strings.HasSuffix(r.URL.Path, ".js"), strings.HasSuffix(r.URL.Path, ".css"), strings.HasSuffix(r.URL.Path, ".svg"):
			w.Header().Set("Cache-Control", "no-store")
		default:
			w.Header().Set("Cache-Control", "no-store")
		}
		policy := "default-src 'self'; img-src 'self' data: blob: http: https:; style-src 'self' 'unsafe-inline'; connect-src 'self' ws: wss:; frame-src 'self' data: blob: http: https:"
		w.Header().Set("Content-Security-Policy", policy)
		if r.URL.Path == "/" {
			r.URL.Path = prefix
		}
		if r.URL.Path == prefix+"icons.js" || r.URL.Path == prefix+"i18n.js" || r.URL.Path == prefix+"locales.js" || r.URL.Path == prefix+"mermaid.min.js" || strings.HasPrefix(r.URL.Path, prefix+"avatars/") || strings.HasPrefix(r.URL.Path, prefix+"xterm/") {
			common.ServeHTTP(w, r)
			return
		}
		files.ServeHTTP(w, r)
	}))
}

/** adminPage：桌面端管理页面 */
func (s *Server) adminPage() http.Handler { return staticHandler("admin", "/admin/") }

/** pwa：手机浏览器应急网页 */
func (s *Server) pwa() http.Handler { return staticHandler("pwa", "/pwa/") }

/** pwaAuth：为已配对浏览器设置只读文件下载用的 HttpOnly Cookie，便于 Safari 与 iPad 直接触发原生文件下载 */
func (s *Server) pwaAuth(w http.ResponseWriter, r *http.Request) {
	tok := bearer(r)
	if tok != "" {
		http.SetCookie(w, &http.Cookie{
			Name:     "pd_dev",
			Value:    tok,
			Path:     "/",
			HttpOnly: true,
			Secure:   r.TLS != nil,
			SameSite: http.SameSiteLaxMode,
			MaxAge:   30 * 24 * 3600,
		})
	}
	writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
}

/** exportLogs：打包电脑端日志（已去除令牌等敏感内容） */
func (s *Server) exportLogs(w http.ResponseWriter, r *http.Request) {
	var buf bytes.Buffer
	if err := logx.Export(s.LogDir, &buf); err != nil {
		writeErr(w, r, err)
		return
	}
	s.audit(r, "logs.export", nil)
	w.Header().Set("Content-Type", "application/zip")
	w.Header().Set("Content-Disposition", `attachment; filename="pocketdesk-host-`+time.Now().Format("20060102-150405")+`.zip"`)
	w.Write(buf.Bytes())
}
