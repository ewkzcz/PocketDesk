/**
 * 文件传输助手跨设备同步：已连接的电脑之间互相读取新增的文字与文件。
 * 文件只先出现「接收」提示，确认后才下载到本机；可设置自动接收小于 10MB 的文件。
 */
package httpapi

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"log/slog"
	"net"
	"net/http"
	"net/url"
	"os"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/ewkzcz/pocketdesk/server/internal/config"
	"github.com/ewkzcz/pocketdesk/server/internal/netutil"
	"github.com/ewkzcz/pocketdesk/server/internal/security"
	"github.com/ewkzcz/pocketdesk/server/internal/store"
)

/** assistantAutoSmallLimit：自动接收的小文件上限（10MB） */
const assistantAutoSmallLimit = 10 << 20

/** assistantSyncEvery：拉取其他电脑新增内容的间隔 */
const assistantSyncEvery = 5 * time.Second

/** assistantRebindEvery：向其他电脑登记反向令牌的间隔 */
const assistantRebindEvery = 10 * time.Minute

/** assistantFeedItem：同步出去的一条文字或文件 */
type assistantFeedItem struct {
	Seq    int64  `json:"seq"`
	Type   string `json:"type"`
	Text   string `json:"text,omitempty"`
	Name   string `json:"name,omitempty"`
	Size   int64  `json:"size,omitempty"`
	SHA256 string `json:"sha256,omitempty"`
	Mime   string `json:"mime,omitempty"`
	Kind   string `json:"kind,omitempty"`
	Ref    string `json:"ref,omitempty"`
}

/** assistantFeedResult：一次拉取的结果 */
type assistantFeedResult struct {
	Items  []assistantFeedItem `json:"items"`
	Latest int64               `json:"latest"`
}

/**
 * AssistantSyncLoop：后台同步其他电脑的文件传输助手
 *
 * 处理流程：
 * 1、每 5 秒拉取一次各电脑新增的文字与文件
 * 2、定期向对方登记反向令牌，让两边都能读到对方的记录
 */
func (s *Server) AssistantSyncLoop(ctx context.Context) {
	ticker := time.NewTicker(assistantSyncEvery)
	defer ticker.Stop()
	for {
		s.syncPeers(ctx)
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
		}
	}
}

/** syncPeers：依次同步每台已连接电脑 */
func (s *Server) syncPeers(ctx context.Context) {
	peers, err := s.Store.Computers(ctx)
	if err != nil {
		return
	}
	for _, p := range peers {
		if ctx.Err() != nil {
			return
		}
		s.syncPeer(ctx, p.Fingerprint)
	}
}

/** localFingerprint：本机证书指纹 */
func (s *Server) localFingerprint() string {
	if s.Identity == nil {
		return ""
	}
	return strings.ToLower(strings.TrimSpace(s.Identity.Fingerprint))
}

/** validFingerprint：判断字符串是否为 64 位 SHA-256 证书指纹 */
func validFingerprint(fp string) bool {
	b, err := hex.DecodeString(strings.TrimSpace(fp))
	return err == nil && len(b) == 32
}

/** syncPeer：同步一台电脑 */
func (s *Server) syncPeer(ctx context.Context, id string) {
	id = strings.ToLower(strings.TrimSpace(id))
	if !validFingerprint(id) || id == s.localFingerprint() {
		return
	}
	peer, err := s.Store.ComputerPeer(ctx, id)
	if err != nil || peer.Token == "" || peer.Address == "" {
		return
	}
	ps, err := s.Store.PeerSync(ctx, id)
	if err != nil {
		return
	}
	// 1、准备反向令牌：使用独立 sync- 前缀，避免覆盖配对生成的设备记录
	if ps.ReverseToken == "" {
		token := security.NewToken()
		if err := s.Store.UpsertDevice(ctx, store.Device{ID: "sync-" + id, Name: peer.Name, Platform: "computer", TokenHash: security.HashToken(token)}); err != nil {
			return
		}
		if err := s.Store.SetPeerReverseToken(ctx, id, token); err != nil {
			return
		}
		ps.ReverseToken = token
	}
	s.setPeerCandidates(peer)
	// 2、定期登记给对方，失败时下次再试
	if s.rebindDue(id) {
		if err := s.rebindPeer(ctx, peer, ps.ReverseToken); err == nil {
			s.markRebound(id)
			s.refreshPeerAddresses(ctx, peer)
		}
	}
	// 3、拉取新增内容
	s.pullPeer(ctx, peer, &ps)
}

/** rebindDue：是否到了向对方登记反向令牌的时间 */
func (s *Server) rebindDue(id string) bool {
	s.syncMu.Lock()
	defer s.syncMu.Unlock()
	if s.syncRebind == nil {
		s.syncRebind = map[string]time.Time{}
	}
	return time.Since(s.syncRebind[id]) >= assistantRebindEvery
}

/** markRebound：记录成功登记的时间 */
func (s *Server) markRebound(id string) {
	s.syncMu.Lock()
	if s.syncRebind == nil {
		s.syncRebind = map[string]time.Time{}
	}
	s.syncRebind[id] = time.Now()
	s.syncMu.Unlock()
}

/** rebindPeer：把自己的反向令牌、证书指纹、端口与地址交给对方，让对方也能读取本机记录 */
func (s *Server) rebindPeer(ctx context.Context, peer store.ComputerPeer, token string) error {
	addresses := []string{}
	for _, a := range netutil.Private() {
		addresses = append(addresses, a.IP)
	}
	body, _ := json.Marshal(map[string]any{
		"token":       token,
		"fingerprint": s.localFingerprint(),
		"name":        s.Cfg.Get().HostName,
		"port":        s.Cfg.Get().Port,
		"addresses":   addresses,
	})
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, "https://"+peer.Address+"/api/computers/rebind", bytes.NewReader(body))
	if err != nil {
		return err
	}
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Authorization", "Bearer "+peer.Token)
	client := &http.Client{Transport: s.computerTransportFor(peer.Fingerprint), Timeout: 15 * time.Second}
	res, err := client.Do(req)
	if err != nil {
		return err
	}
	defer res.Body.Close()
	if res.StatusCode != http.StatusOK {
		return fmt.Errorf("rebind: %s", res.Status)
	}
	return nil
}

/** computerRebind：接收另一台电脑登记的反向令牌，之后本机也能读取它的记录 */
func (s *Server) computerRebind(w http.ResponseWriter, r *http.Request) {
	d := deviceOf(r)
	if d.ID == "" || d.Platform == "android" || d.Platform == "ios" {
		writeErr(w, r, errf(403, "not_computer", "只有电脑之间可以同步"))
		return
	}
	var in struct {
		Token       string   `json:"token"`
		Fingerprint string   `json:"fingerprint"`
		Name        string   `json:"name"`
		Port        int      `json:"port"`
		Addresses   []string `json:"addresses"`
	}
	if err := readJSON(r, &in); err != nil {
		writeErr(w, r, err)
		return
	}
	if len(in.Token) < 32 || in.Port < 1 || in.Port > 65535 {
		writeErr(w, r, errf(400, "bad_rebind", "电脑同步信息无效"))
		return
	}
	// 1、确定对方电脑的真实证书指纹（优先使用配对时登记的 install_id，绝不用随机设备 ID）
	devFP := strings.ToLower(strings.TrimSpace(d.InstallID))
	inFP := strings.ToLower(strings.TrimSpace(in.Fingerprint))
	var fp string
	switch {
	case validFingerprint(devFP):
		if inFP != "" && inFP != devFP {
			writeErr(w, r, errf(400, "bad_rebind", "电脑证书指纹不一致"))
			return
		}
		fp = devFP
	case validFingerprint(inFP):
		fp = inFP
	default:
		writeErr(w, r, errf(400, "bad_rebind", "缺少对方电脑证书指纹"))
		return
	}
	if fp == s.localFingerprint() {
		writeErr(w, r, errf(400, "bad_rebind", "不能连接本机"))
		return
	}
	// 2、优先用这次请求的来源地址，其次用它报上来的局域网或 Tailscale 地址
	host, _, err := net.SplitHostPort(r.RemoteAddr)
	if err != nil {
		host = strings.Trim(r.RemoteAddr, "[]")
	}
	ip := net.ParseIP(strings.Trim(host, "[]"))
	address := ""
	if ip != nil && netutil.Classify(ip) != "" {
		address = netutil.HostPort(host, in.Port)
	}
	if address == "" {
		for _, a := range in.Addresses {
			if x := net.ParseIP(a); x != nil && netutil.Classify(x) != "" {
				address = netutil.HostPort(a, in.Port)
				break
			}
		}
	}
	if address == "" {
		writeErr(w, r, errf(400, "bad_address", "找不到可以回连的地址"))
		return
	}
	allAddrs := []string{address}
	for _, a := range in.Addresses {
		if x := net.ParseIP(a); x != nil && netutil.Classify(x) != "" {
			allAddrs = append(allAddrs, netutil.HostPort(a, in.Port))
		}
	}
	// 3、保存这台电脑，供本机反向读取它的文件传输助手
	name := strings.TrimSpace(in.Name)
	if name == "" {
		name = d.Name
	}
	savedPeer := store.ComputerPeer{Fingerprint: fp, Name: name, Address: address, Addresses: allAddrs, Token: in.Token}
	if err := s.Store.SaveComputer(r.Context(), savedPeer); err != nil {
		writeErr(w, r, err)
		return
	}
	s.setPeerCandidates(savedPeer)
	writeJSON(w, 200, map[string]bool{"ok": true})
}

/**
 * pullPeer：拉取一台电脑新增的内容
 *
 * 处理流程：
 * 1、第一次同步只记下对方当前的位置，不补发旧记录
 * 2、之后按游标分批拉取，文字直接写入本机助手，文件登记为待接收
 * 3、开启自动接收且文件小于 10MB 时马上下载
 */
func (s *Server) pullPeer(ctx context.Context, peer store.ComputerPeer, ps *store.PeerSync) {
	if !ps.Initialized {
		result, err := s.fetchAssistantFeed(ctx, peer, -1)
		if err != nil {
			return
		}
		_ = s.Store.SetPeerCursor(ctx, peer.Fingerprint, result.Latest)
		ps.Cursor, ps.Initialized = result.Latest, true
		return
	}
	// 分批拉取，最多连续 5 批，避免一次同步卡太久
	for batch := 0; batch < 5; batch++ {
		before := ps.Cursor
		result, err := s.fetchAssistantFeed(ctx, peer, ps.Cursor)
		if err != nil {
			return
		}
		if len(result.Items) == 0 {
			if result.Latest > ps.Cursor {
				_ = s.Store.SetPeerCursor(ctx, peer.Fingerprint, result.Latest)
				ps.Cursor = result.Latest
			}
			return
		}
		cfg := s.Cfg.Get().AssistantSync
		for _, item := range result.Items {
			if ctx.Err() != nil {
				return
			}
			switch item.Type {
			case "text":
				if strings.TrimSpace(item.Text) == "" {
					continue
				}
				_ = s.emit(ctx, AssistantID, "msg.peer", map[string]any{
					"text": item.Text, "from": peer.Name, "peer": peer.Fingerprint,
				}, "来自 "+peer.Name+"："+firstLine(item.Text))
			case "file":
				if !cfg.Receive || item.Name == "" || item.Ref == "" {
					continue
				}
				// 同一文件若已在本机文件传输助手里（如同一安装包同时推给多台电脑），不再重复建卡
				if s.hasActiveAssistantFile(ctx, item.Name, item.SHA256, item.Size) {
					continue
				}
				relay, created, err := s.Store.CreateRelay(ctx, store.AssistantRelay{
					ID: security.NewID(), Source: peer.Fingerprint, SourceSeq: item.Seq,
					Kind: item.Kind, Ref: item.Ref, Name: item.Name, Size: item.Size,
					SHA256: item.SHA256, Mime: item.Mime,
				})
				if err != nil || !created {
					continue
				}
				_ = s.emit(ctx, AssistantID, "file", map[string]any{
					"direction": "down", "relayId": relay.ID, "name": relay.Name, "size": relay.Size,
					"sha256": relay.SHA256, "mime": relay.Mime, "relayed": true, "from": peer.Name, "peer": peer.Fingerprint,
				}, filePreview(relay.Name, relay.Mime))
				// 自动接收小文件
				if cfg.AutoSmall && relay.Size > 0 && relay.Size <= assistantAutoSmallLimit {
					go func(id string) {
						if _, err := s.acceptRelayItem(context.Background(), id); err != nil {
							slog.Warn("自动接收文件失败", "relay", id, "err", err)
						}
					}(relay.ID)
				}
			}
		}
		if result.Latest <= before {
			return
		}
		_ = s.Store.SetPeerCursor(ctx, peer.Fingerprint, result.Latest)
		ps.Cursor = result.Latest
	}
}

/** fetchAssistantFeed：读取对方新增的助手记录；after 小于 0 时只返回当前位置 */
func (s *Server) fetchAssistantFeed(ctx context.Context, peer store.ComputerPeer, after int64) (assistantFeedResult, error) {
	var out assistantFeedResult
	u := "https://" + peer.Address + "/api/assistant/feed"
	if after >= 0 {
		u += "?after=" + strconv.FormatInt(after, 10)
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, u, nil)
	if err != nil {
		return out, err
	}
	req.Header.Set("Authorization", "Bearer "+peer.Token)
	client := &http.Client{Transport: s.computerTransportFor(peer.Fingerprint), Timeout: 20 * time.Second}
	res, err := client.Do(req)
	if err != nil {
		return out, err
	}
	defer res.Body.Close()
	if res.StatusCode != http.StatusOK {
		return out, fmt.Errorf("feed: %s", res.Status)
	}
	err = json.NewDecoder(io.LimitReader(res.Body, 16<<20)).Decode(&out)
	return out, err
}

/** assistantFeed：给其他电脑读取本机助手新增记录（只返回本机自己产生的文字与文件） */
func (s *Server) assistantFeed(w http.ResponseWriter, r *http.Request) {
	d := deviceOf(r)
	if d.ID == "" || d.Platform == "android" || d.Platform == "ios" {
		writeErr(w, r, errf(403, "not_computer", "只有电脑之间可以同步"))
		return
	}
	sess, err := s.Store.Session(r.Context(), AssistantID)
	if err != nil {
		writeErr(w, r, err)
		return
	}
	result := assistantFeedResult{Latest: sess.LastSeq}
	afterRaw := r.URL.Query().Get("after")
	if afterRaw == "" {
		writeJSON(w, 200, result)
		return
	}
	after, _ := strconv.ParseInt(afterRaw, 10, 64)
	evs, err := s.Store.EventsAfter(r.Context(), AssistantID, after, 200)
	if err != nil {
		writeErr(w, r, err)
		return
	}
	if len(evs) > 0 {
		// 只把这一批检查到的最后一条作为游标，没读完的记录下一批继续处理
		result.Latest = evs[len(evs)-1].Seq
	}
	for _, e := range evs {
		var d map[string]any
		if json.Unmarshal(e.Data, &d) != nil {
			continue
		}
		switch e.Type {
		case "msg.user", "msg.host":
			text, _ := d["text"].(string)
			if strings.TrimSpace(text) == "" {
				continue
			}
			result.Items = append(result.Items, assistantFeedItem{Seq: e.Seq, Type: "text", Text: text})
		case "file":
			if relayed, _ := d["relayed"].(bool); relayed {
				continue
			}
			dir, _ := d["direction"].(string)
			switch dir {
			case "down":
				id, _ := d["outboxId"].(string)
				name, _ := d["name"].(string)
				if id == "" || name == "" {
					continue
				}
				result.Items = append(result.Items, assistantFeedItem{
					Seq: e.Seq, Type: "file", Kind: "outbox", Ref: id, Name: name,
					Size: jsonInt(d["size"]), SHA256: jsonStr(d["sha256"]), Mime: jsonStr(d["mime"]),
				})
			case "up":
				name, _ := d["name"].(string)
				if name == "" {
					continue
				}
				result.Items = append(result.Items, assistantFeedItem{
					Seq: e.Seq, Type: "file", Kind: "assistant", Ref: strconv.FormatInt(e.Seq, 10), Name: name,
					Size: jsonInt(d["size"]), SHA256: jsonStr(d["sha256"]), Mime: jsonStr(d["mime"]),
				})
			}
		}
	}
	writeJSON(w, 200, result)
}

/** jsonStr：取字符串字段 */
func jsonStr(v any) string {
	s, _ := v.(string)
	return s
}

/** jsonInt：取数字字段 */
func jsonInt(v any) int64 {
	switch n := v.(type) {
	case float64:
		return int64(n)
	case int64:
		return n
	case int:
		return int64(n)
	}
	return 0
}

/** assistantSyncSettings：读取跨设备接收设置 */
func (s *Server) assistantSyncSettings(w http.ResponseWriter, r *http.Request) {
	cfg := s.Cfg.Get().AssistantSync
	writeJSON(w, 200, cfg)
}

/** setAssistantSyncSettings：修改跨设备接收设置 */
func (s *Server) setAssistantSyncSettings(w http.ResponseWriter, r *http.Request) {
	var in struct {
		Receive   bool `json:"receive"`
		AutoSmall bool `json:"autoSmall"`
	}
	if err := readJSON(r, &in); err != nil {
		writeErr(w, r, err)
		return
	}
	cfg, err := s.Cfg.Update(func(c *config.Config) {
		c.AssistantSync.Receive = in.Receive
		c.AssistantSync.AutoSmall = in.AutoSmall
	})
	if err != nil {
		writeErr(w, r, err)
		return
	}
	s.Hub.PublishGlobal("assistant.sync", cfg.AssistantSync)
	writeJSON(w, 200, cfg.AssistantSync)
}

/** relayAccept：接收其他电脑发来的文件 */
func (s *Server) relayAccept(w http.ResponseWriter, r *http.Request) {
	it, err := s.acceptRelayItem(r.Context(), r.PathValue("id"))
	if err != nil {
		writeErr(w, r, err)
		return
	}
	writeJSON(w, 200, map[string]any{
		"path":     it.Path,
		"outboxId": it.ID,
		"name":     it.Name,
		"size":     it.Size,
		"sha256":   it.SHA256,
	})
}

/** relayLock：按中转编号加锁，避免自动接收与手动点击同时下载两遍 */
func (s *Server) relayLock(id string) func() {
	s.syncMu.Lock()
	if s.relayLocks == nil {
		s.relayLocks = map[string]*sync.Mutex{}
	}
	mu := s.relayLocks[id]
	if mu == nil {
		mu = &sync.Mutex{}
		s.relayLocks[id] = mu
	}
	s.syncMu.Unlock()
	mu.Lock()
	return mu.Unlock
}

/** hasActiveAssistantFile：判断当前未清空的助手记录里是否已有同一内容的文件 */
func (s *Server) hasActiveAssistantFile(ctx context.Context, name, sha string, size int64) bool {
	if sha == "" || name == "" {
		return false
	}
	for _, typ := range []string{"file", "relay.file"} {
		evs, err := s.Store.EventsOfType(ctx, AssistantID, typ)
		if err != nil {
			continue
		}
		for _, e := range evs {
			var d map[string]any
			if json.Unmarshal(e.Data, &d) != nil {
				continue
			}
			evName := jsonStr(d["name"])
			evSHA := jsonStr(d["sha256"])
			evSize := jsonInt(d["size"])
			if evName == name && evSHA != "" && strings.EqualFold(evSHA, sha) && (size <= 0 || evSize <= 0 || evSize == size) {
				return true
			}
		}
	}
	return false
}

/** relayIgnore：忽略其他电脑发来的文件 */
func (s *Server) relayIgnore(w http.ResponseWriter, r *http.Request) {
	if err := s.ignoreRelay(r.Context(), r.PathValue("id")); err != nil {
		writeErr(w, r, err)
		return
	}
	writeJSON(w, 200, map[string]bool{"ok": true})
}

/** ignoreRelay：把中转记录标为已忽略 */
func (s *Server) ignoreRelay(ctx context.Context, id string) error {
	relay, err := s.Store.Relay(ctx, id)
	if err != nil {
		return err
	}
	if relay.Status != store.RelayPending {
		return nil
	}
	if err := s.Store.SetRelayStatus(ctx, id, store.RelayIgnored, ""); err != nil {
		return err
	}
	_ = s.emit(ctx, AssistantID, "relay.update", map[string]any{"relayId": id, "status": store.RelayIgnored, "name": relay.Name}, "")
	return nil
}

/**
 * acceptRelayItem：确认接收一条中转文件并放进本机发件箱
 *
 * 处理流程：
 * 1、从来源电脑下载文件到临时文件并校验 SHA-256
 * 2、静默登记到本机发件箱（手机可继续接收），不新增重复消息
 * 3、通过 relay.update 把出站编号回填到原文件消息并更新中转状态
 */
func (s *Server) acceptRelayItem(ctx context.Context, id string) (store.OutboxItem, error) {
	unlock := s.relayLock(id)
	defer unlock()

	relay, err := s.Store.Relay(ctx, id)
	if err != nil {
		return store.OutboxItem{}, err
	}
	if relay.Status == store.RelayDone {
		if it, err := s.Store.OutboxByPath(ctx, relay.Path); err == nil {
			if _, stErr := os.Stat(it.Path); stErr == nil {
				return it, nil
			}
		}
		if _, stErr := os.Stat(relay.Path); stErr == nil {
			return store.OutboxItem{Path: relay.Path, Name: relay.Name, Size: relay.Size, SHA256: relay.SHA256}, nil
		}
	}
	if relay.Status != store.RelayPending && relay.Status != store.RelayDone {
		return store.OutboxItem{}, errf(409, "relay_closed", "这条文件已忽略")
	}
	if !s.Cfg.Get().AssistantSync.Receive {
		return store.OutboxItem{}, errf(403, "receive_off", "已关闭接收其他设备的文件")
	}
	peer, err := s.Store.ComputerPeer(ctx, relay.Source)
	if err != nil {
		return store.OutboxItem{}, errf(404, "relay_source_missing", "找不到来源电脑，请重新连接")
	}
	// 1、下载
	res, err := s.openRelaySource(ctx, peer, relay)
	if err != nil {
		return store.OutboxItem{}, err
	}
	defer res.Body.Close()
	tmp, err := os.CreateTemp("", ".pd-relay-*")
	if err != nil {
		return store.OutboxItem{}, err
	}
	tmpPath := tmp.Name()
	defer os.Remove(tmpPath)
	h := sha256.New()
	size, err := io.Copy(io.MultiWriter(tmp, h), res.Body)
	tmp.Close()
	if err != nil {
		return store.OutboxItem{}, errf(502, "relay_download", "下载文件失败，请稍后重试")
	}
	if relay.Size > 0 && size != relay.Size {
		return store.OutboxItem{}, errf(502, "relay_size", "文件大小不一致，请让来源电脑重新发送")
	}
	sum := hex.EncodeToString(h.Sum(nil))
	if relay.SHA256 != "" && !strings.EqualFold(sum, relay.SHA256) {
		return store.OutboxItem{}, errf(502, "relay_checksum", "文件校验失败，请让来源电脑重新发送")
	}
	// 2、放进本机收件目录并静默登记待发，回填到同一条文件消息
	f, err := os.Open(tmpPath)
	if err != nil {
		return store.OutboxItem{}, err
	}
	item, err := s.Outbox.SendReaderQuiet(ctx, f, relay.Name, "")
	f.Close()
	if err != nil {
		return store.OutboxItem{}, err
	}
	if err := s.Store.SetRelayStatus(ctx, id, store.RelayDone, item.Path); err != nil {
		return store.OutboxItem{}, err
	}
	s.Hub.PublishGlobal("outbox.new", item)
	_ = s.emit(ctx, AssistantID, "relay.update", map[string]any{
		"relayId": id, "status": store.RelayDone, "name": relay.Name,
		"path": item.Path, "outboxId": item.ID, "size": item.Size, "sha256": item.SHA256, "mime": relay.Mime,
	}, "")
	return item, nil
}

/** openRelaySource：按来源电脑的记录打开远程文件 */
func (s *Server) openRelaySource(ctx context.Context, peer store.ComputerPeer, relay store.AssistantRelay) (*http.Response, error) {
	var path string
	switch relay.Kind {
	case "outbox":
		path = "/api/outbox/" + url.PathEscape(relay.Ref) + "/file"
	case "assistant":
		path = "/api/assistant/file?seq=" + url.QueryEscape(relay.Ref)
	default:
		return nil, errf(400, "relay_bad_kind", "文件记录无效")
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, "https://"+peer.Address+path, nil)
	if err != nil {
		return nil, err
	}
	req.Header.Set("Authorization", "Bearer "+peer.Token)
	client := &http.Client{Transport: s.computerTransportFor(peer.Fingerprint), Timeout: 300 * time.Second}
	res, err := client.Do(req)
	if err != nil {
		return nil, errf(502, "relay_offline", "来源电脑暂时连不上，请稍后重试")
	}
	if res.StatusCode != http.StatusOK {
		res.Body.Close()
		return nil, errf(502, "relay_source", "来源电脑上的文件不存在或已被移动")
	}
	return res, nil
}
