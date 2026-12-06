//go:build darwin

package desktop

import (
	"net/http"
	"net/http/httptest"
	"testing"
)

func TestCloseActivityReadsAdminActivity(t *testing.T) {
	active := false
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/admin/api/activity" || r.Header.Get("X-PD-Key") != "key" {
			http.NotFound(w, r)
			return
		}
		if active {
			_, _ = w.Write([]byte(`{"activeSessions":[{"id":"s1"}],"pendingTransfers":0,"activeDocumentChats":0}`))
			return
		}
		_, _ = w.Write([]byte(`{"activeSessions":[],"pendingTransfers":0,"activeDocumentChats":0}`))
	}))
	defer srv.Close()
	closeBase, closeKey = srv.URL, "key"
	if closeActivity() {
		t.Fatal("没有任务时不应弹三选一")
	}
	active = true
	if !closeActivity() {
		t.Fatal("有运行中会话时应弹三选一")
	}
}
