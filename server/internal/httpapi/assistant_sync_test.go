package httpapi

import (
	"bytes"
	"context"
	"crypto/tls"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
	"time"

	"github.com/ewkzcz/pocketdesk/server/internal/security"
	"github.com/ewkzcz/pocketdesk/server/internal/store"
)

func TestComputerRebindUsesFingerprintAndDoesNotOverwritePairToken(t *testing.T) {
	s := newTestServer(t)
	localFP := strings.Repeat("a", 64)
	peerFP := strings.Repeat("b", 64)
	s.Identity = &security.Identity{Fingerprint: localFP}

	ctx := context.Background()
	pairToken := "pair-token-0123456789abcdef0123456789abcdef"
	pairHash := security.HashToken(pairToken)
	if _, err := s.Store.CreateDevice(ctx, store.Device{
		ID:        "375d29eb60cb155f908a1e784605205b",
		Name:      "WIN-PEER",
		Platform:  "windows",
		TokenHash: pairHash,
	}); err != nil {
		t.Fatal(err)
	}
	if _, err := s.Store.ReplaceInstall(ctx, "375d29eb60cb155f908a1e784605205b", peerFP, "WIN-PEER", "windows"); err != nil {
		t.Fatal(err)
	}

	h := s.Handler()
	rebindReq := func(payload map[string]any) *httptest.ResponseRecorder {
		b, _ := json.Marshal(payload)
		req := httptest.NewRequest(http.MethodPost, "/api/computers/rebind", bytes.NewReader(b))
		req.RemoteAddr = "100.96.71.103:54321"
		req.Header.Set("Authorization", "Bearer "+pairToken)
		req.Header.Set("Content-Type", "application/json")
		rec := httptest.NewRecorder()
		h.ServeHTTP(rec, req)
		return rec
	}

	// 1、配对设备登记反向令牌时，必须保存其 install_id（64 位证书指纹），绝不能用 32 位 device ID
	reverseTok := "reverse-token-0123456789abcdef0123456789"
	rec := rebindReq(map[string]any{
		"token":     reverseTok,
		"name":      "WIN-PEER",
		"port":      8443,
		"addresses": []string{"100.96.71.103"},
	})
	if rec.Code != http.StatusOK {
		t.Fatalf("rebind status=%d body=%s", rec.Code, rec.Body.String())
	}
	peers, err := s.Store.Computers(ctx)
	if err != nil {
		t.Fatal(err)
	}
	if len(peers) != 1 || peers[0].Fingerprint != peerFP || peers[0].Address != "100.96.71.103:8443" {
		t.Fatalf("computers = %+v, want fingerprint %s", peers, peerFP)
	}

	// 2、声明的指纹与 install_id 不一致时必须拒绝
	recMismatch := rebindReq(map[string]any{
		"token":       reverseTok,
		"fingerprint": strings.Repeat("c", 64),
		"name":        "WIN-PEER",
		"port":        8443,
		"addresses":   []string{"100.96.71.103"},
	})
	if recMismatch.Code != http.StatusBadRequest {
		t.Fatalf("mismatch fingerprint status=%d, want 400", recMismatch.Code)
	}

	// 3、syncPeer 即使碰到历史残留的 32 位无效记录也不应覆盖原配对设备令牌；合法指纹应写入 sync- 前缀设备
	badID := "375d29eb60cb155f908a1e784605205b"
	if err := s.Store.SaveComputer(ctx, store.ComputerPeer{Fingerprint: badID, Name: "BAD", Address: "100.96.71.103:8443", Token: reverseTok}); err != nil {
		t.Fatal(err)
	}
	s.syncPeer(ctx, badID)
	d, err := s.Store.DeviceByTokenHash(ctx, pairHash)
	if err != nil || d.ID != badID {
		t.Fatalf("original pair token overwritten or missing: err=%v d=%+v", err, d)
	}

	// 标记已到达 rebind 冷却，避免真实发起 HTTPS 请求，只验证反向令牌落库隔离
	s.markRebound(peerFP)
	s.syncPeer(ctx, peerFP)
	if d, err := s.Store.DeviceByTokenHash(ctx, pairHash); err != nil || d.ID != badID {
		t.Fatalf("pair token changed after syncPeer(peerFP): err=%v d=%+v", err, d)
	}
	ps, err := s.Store.PeerSync(ctx, peerFP)
	if err != nil || ps.ReverseToken == "" {
		t.Fatalf("peer_sync = %+v, err=%v", ps, err)
	}
	syncDev, err := s.Store.Device(ctx, "sync-"+peerFP)
	if err != nil || syncDev.TokenHash != security.HashToken(ps.ReverseToken) {
		t.Fatalf("sync device = %+v, err=%v", syncDev, err)
	}
}

func TestPWADownloadCookieReadOnly(t *testing.T) {
	s := newTestServer(t)
	ctx := context.Background()
	tok := "pwa-test-token-0123456789abcdef0123456789"
	dev, err := s.Store.CreateDevice(ctx, store.Device{
		ID:        "ipad-web-1",
		Name:      "iPad Safari",
		Platform:  "web",
		TokenHash: security.HashToken(tok),
	})
	if err != nil {
		t.Fatal(err)
	}
	fPath := filepath.Join(t.TempDir(), "hello.txt")
	if err := os.WriteFile(fPath, []byte("from-computer-payload"), 0o644); err != nil {
		t.Fatal(err)
	}
	outItem, err := s.Store.UpsertOutbox(ctx, store.OutboxItem{
		ID:     "ob-test-1",
		Path:   fPath,
		Name:   "hello.txt",
		Size:   21,
		SHA256: strings.Repeat("0", 64),
	})
	if err != nil {
		t.Fatal(err)
	}
	if err := s.EnsureAssistant(ctx); err != nil {
		t.Fatal(err)
	}
	ev, err := s.Store.AppendEvent(ctx, AssistantID, "file", map[string]any{
		"direction": "down",
		"outboxId":  outItem.ID,
		"name":      outItem.Name,
		"path":      outItem.Path,
		"size":      outItem.Size,
	})
	if err != nil {
		t.Fatal(err)
	}

	h := s.Handler()
	reqAuth := httptest.NewRequest(http.MethodPost, "/api/pwa/auth", nil)
	reqAuth.RemoteAddr = "127.0.0.1:12345"
	reqAuth.Header.Set("Authorization", "Bearer "+tok)
	recAuth := httptest.NewRecorder()
	h.ServeHTTP(recAuth, reqAuth)
	if recAuth.Code != http.StatusOK {
		t.Fatalf("pwa auth failed: code=%d body=%s", recAuth.Code, recAuth.Body.String())
	}
	cookies := recAuth.Result().Cookies()
	if len(cookies) == 0 || cookies[0].Name != "pd_dev" || !cookies[0].HttpOnly {
		t.Fatalf("expected HttpOnly pd_dev cookie, got %+v", cookies)
	}
	cookie := cookies[0]

	// 1、Cookie 可直接用于只读文件下载（Safari 原生 <a download>）
	reqOut := httptest.NewRequest(http.MethodGet, "/api/outbox/"+outItem.ID+"/file?download=1", nil)
	reqOut.RemoteAddr = "127.0.0.1:12345"
	reqOut.AddCookie(cookie)
	recOut := httptest.NewRecorder()
	h.ServeHTTP(recOut, reqOut)
	if recOut.Code != http.StatusOK || recOut.Body.String() != "from-computer-payload" {
		t.Fatalf("outbox cookie download failed: code=%d body=%s", recOut.Code, recOut.Body.String())
	}

	reqSeq := httptest.NewRequest(http.MethodGet, "/api/assistant/file?seq="+strconv.FormatInt(ev.Seq, 10)+"&dl=1", nil)
	reqSeq.RemoteAddr = "127.0.0.1:12345"
	reqSeq.AddCookie(cookie)
	recSeq := httptest.NewRecorder()
	h.ServeHTTP(recSeq, reqSeq)
	if recSeq.Code != http.StatusOK || recSeq.Body.String() != "from-computer-payload" {
		t.Fatalf("assistant file cookie download failed: code=%d body=%s", recSeq.Code, recSeq.Body.String())
	}

	// 2、状态修改接口（POST）不得接受 Cookie-only 鉴权，防止 CSRF
	reqAck := httptest.NewRequest(http.MethodPost, "/api/outbox/"+outItem.ID+"/ack", nil)
	reqAck.RemoteAddr = "127.0.0.1:12345"
	reqAck.AddCookie(cookie)
	recAck := httptest.NewRecorder()
	h.ServeHTTP(recAck, reqAck)
	if recAck.Code != http.StatusUnauthorized {
		t.Fatalf("expected 401 for POST with cookie-only auth (dev=%s), got code=%d", dev.ID, recAck.Code)
	}
}

func TestComputerProxyMultiAddressFailoverAndUnauthorized(t *testing.T) {
	s := newTestServer(t)
	id, err := security.LoadOrCreateIdentity(t.TempDir(), "remote-peer")
	if err != nil {
		t.Fatal(err)
	}
	peerSrv := httptest.NewUnstartedServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/api/ws" {
			http.Error(w, "unauthorized", http.StatusUnauthorized)
			return
		}
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`{"name":"MAC-PEER","port":8443,"addresses":[]}`))
	}))
	peerSrv.TLS = &tls.Config{Certificates: []tls.Certificate{id.Cert}}
	peerSrv.StartTLS()
	defer peerSrv.Close()

	liveHost := strings.TrimPrefix(peerSrv.URL, "https://")
	deadHost := "127.0.0.1:1"
	ctx := context.Background()
	if err := s.Store.SaveComputer(ctx, store.ComputerPeer{
		Fingerprint: id.Fingerprint,
		Name:        "MAC-PEER",
		Address:     deadHost,
		Addresses:   []string{deadHost, liveHost},
		Token:       "peer-tok-0123456789abcdef0123456789abcdef",
	}); err != nil {
		t.Fatal(err)
	}

	// 1、主地址不可达时应自动故障转移到备选地址，并更新活跃地址
	rec := adminReq(t, s.AdminHandler(), http.MethodGet, "/admin/computers/"+id.Fingerprint+"/api/host", nil)
	if rec.Code != http.StatusOK || !strings.Contains(rec.Body.String(), "MAC-PEER") {
		t.Fatalf("failover proxy failed: code=%d body=%s", rec.Code, rec.Body.String())
	}
	deadline := time.Now().Add(2 * time.Second)
	for time.Now().Before(deadline) {
		p, err := s.Store.ComputerPeer(ctx, id.Fingerprint)
		if err == nil && p.Address == liveHost {
			break
		}
		time.Sleep(20 * time.Millisecond)
	}
	p, err := s.Store.ComputerPeer(ctx, id.Fingerprint)
	if err != nil || p.Address != liveHost {
		t.Fatalf("expected active address updated to %q, got %+v err=%v", liveHost, p, err)
	}

	// 2、对端返回 401 时应返回清晰的重新配对提示 JSON
	unauthRec := adminReq(t, s.AdminHandler(), http.MethodGet, "/admin/computers/"+id.Fingerprint+"/api/ws", nil)
	if unauthRec.Code != http.StatusUnauthorized || !strings.Contains(unauthRec.Body.String(), "computer_unauthorized") {
		t.Fatalf("expected computer_unauthorized 401, got code=%d body=%s", unauthRec.Code, unauthRec.Body.String())
	}
}
