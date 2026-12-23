package httpapi

import (
	"bytes"
	"context"
	"crypto/sha256"
	"crypto/tls"
	"encoding/hex"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
	"time"

	"github.com/ewkzcz/pocketdesk/server/internal/config"
	"github.com/ewkzcz/pocketdesk/server/internal/outbox"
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

func TestAssistantSyncUnifiedFileAndDeduplication(t *testing.T) {
	s := newTestServer(t)
	outDir := t.TempDir()
	s.Outbox = outbox.New(s.Store, func() string { return outDir })
	s.Outbox.OnNew = s.OnOutboxNew
	_, _ = s.Cfg.Update(func(c *config.Config) {
		c.AssistantSync.Receive = true
		c.AssistantSync.AutoSmall = false
	})
	ctx := context.Background()
	if err := s.EnsureAssistant(ctx); err != nil {
		t.Fatal(err)
	}
	peerID, err := security.LoadOrCreateIdentity(t.TempDir(), "win-peer")
	if err != nil {
		t.Fatal(err)
	}

	apkPayload := []byte("fake-apk-payload-for-unified-assistant-test")
	sumBytes := sha256.Sum256(apkPayload)
	apkSHA := hex.EncodeToString(sumBytes[:])
	otherPayload := []byte("only-from-peer-computer-document")
	otherSum := sha256.Sum256(otherPayload)
	otherSHA := hex.EncodeToString(otherSum[:])

	// 1、本地已发送一份 PocketDesk-1.0.39-arm64.apk（模拟同时推给 Mac 和 Windows）
	localPath := filepath.Join(t.TempDir(), "PocketDesk-1.0.39-arm64.apk")
	if err := os.WriteFile(localPath, apkPayload, 0o644); err != nil {
		t.Fatal(err)
	}
	if _, err := s.Outbox.Send(ctx, localPath, ""); err != nil {
		t.Fatal(err)
	}

	// 对端电脑也发了同一份 APK（seq=10）以及对端独有的 doc.pdf（seq=11）
	peerSrv := httptest.NewUnstartedServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/api/assistant/feed":
			w.Header().Set("Content-Type", "application/json")
			_ = json.NewEncoder(w).Encode(assistantFeedResult{
				Latest: 11,
				Items: []assistantFeedItem{
					{
						Seq: 10, Type: "file", Kind: "outbox", Ref: "peer-o1",
						Name: "PocketDesk-1.0.39-arm64.apk", Size: int64(len(apkPayload)), SHA256: apkSHA,
					},
					{
						Seq: 11, Type: "file", Kind: "outbox", Ref: "peer-o2",
						Name: "doc.pdf", Size: int64(len(otherPayload)), SHA256: otherSHA, Mime: "application/pdf",
					},
				},
			})
		case "/api/outbox/peer-o2/file":
			_, _ = w.Write(otherPayload)
		default:
			http.NotFound(w, r)
		}
	}))
	peerSrv.TLS = &tls.Config{Certificates: []tls.Certificate{peerID.Cert}}
	peerSrv.StartTLS()
	defer peerSrv.Close()

	peerAddr := strings.TrimPrefix(peerSrv.URL, "https://")
	peer := store.ComputerPeer{
		Fingerprint: peerID.Fingerprint,
		Name:        "WIN-B7A2",
		Address:     peerAddr,
		Token:       "peer-tok-0123456789abcdef0123456789abcdef",
	}
	if err := s.Store.SaveComputer(ctx, peer); err != nil {
		t.Fatal(err)
	}

	// 2、执行同步拉取
	ps := store.PeerSync{Peer: peer.Fingerprint, Initialized: true, Cursor: 0}
	s.pullPeer(ctx, peer, &ps)

	evs, err := s.Store.EventsAfter(ctx, AssistantID, 0, 100)
	if err != nil {
		t.Fatal(err)
	}
	// 不得产生任何 relay.file 异形消息；同内容 APK 不重复，只保留本地 APK + 对端 doc.pdf 共 2 条 file
	var fileSeq int64
	var relayID string
	fileCount := 0
	for _, ev := range evs {
		if ev.Type == "relay.file" {
			t.Fatalf("unexpected relay.file event emitted: seq=%d data=%s", ev.Seq, ev.Data)
		}
		if ev.Type == "file" {
			fileCount++
			var d map[string]any
			_ = json.Unmarshal(ev.Data, &d)
			if jsonStr(d["name"]) == "doc.pdf" {
				fileSeq = ev.Seq
				relayID = jsonStr(d["relayId"])
				if jsonStr(d["direction"]) != "down" {
					t.Fatalf("expected unified direction=down on peer file, got %s", ev.Data)
				}
			}
		}
	}
	if fileCount != 2 || relayID == "" || fileSeq == 0 {
		t.Fatalf("expected 2 unified file events (deduped APK + doc.pdf), got count=%d evs=%+v", fileCount, evs)
	}

	// 3、点击下载 /api/assistant/file?seq=... 时应自动接收并直接返回对端文件，且通过 relay.update 回填 outboxId，不再追加第二条 file
	rec := adminReq(t, s.AdminHandler(), http.MethodGet, "/admin/api/assistant/file?seq="+strconv.FormatInt(fileSeq, 10)+"&dl=1", nil)
	if rec.Code != http.StatusOK || rec.Body.String() != string(otherPayload) {
		t.Fatalf("admin assistant file download failed: code=%d body=%q", rec.Code, rec.Body.String())
	}

	// 再次调 /api/assistant/relays/{id}/accept 幂等返回 outboxId 与 path
	acceptRec := adminReq(t, s.AdminHandler(), http.MethodPost, "/admin/api/assistant/relays/"+relayID+"/accept", nil)
	if acceptRec.Code != http.StatusOK {
		t.Fatalf("relayAccept status=%d body=%s", acceptRec.Code, acceptRec.Body.String())
	}
	var accepted map[string]any
	if err := json.Unmarshal(acceptRec.Body.Bytes(), &accepted); err != nil {
		t.Fatal(err)
	}
	if jsonStr(accepted["outboxId"]) == "" || jsonStr(accepted["path"]) == "" {
		t.Fatalf("expected outboxId and path from relayAccept, got %+v", accepted)
	}

	// 事件流中仍只有 2 条 file，外加 1 条 relay.update
	evsAfter, err := s.Store.EventsAfter(ctx, AssistantID, 0, 100)
	if err != nil {
		t.Fatal(err)
	}
	finalFiles, updateCount := 0, 0
	for _, ev := range evsAfter {
		switch ev.Type {
		case "file":
			finalFiles++
		case "relay.update":
			updateCount++
			var d map[string]any
			_ = json.Unmarshal(ev.Data, &d)
			if jsonStr(d["outboxId"]) == "" {
				t.Fatalf("relay.update missing outboxId: %s", ev.Data)
			}
		}
	}
	if finalFiles != 2 || updateCount != 1 {
		t.Fatalf("expected 2 file + 1 relay.update, got files=%d updates=%d", finalFiles, updateCount)
	}
}
