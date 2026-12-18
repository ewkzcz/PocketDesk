/** 电脑间配对、已保存连接和远程文件与 Agent 的访问入口。 */
package httpapi

import (
	"bytes"
	"context"
	"crypto/tls"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"net"
	"net/http"
	"net/http/httputil"
	"net/url"
	"runtime"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/ewkzcz/pocketdesk/server/internal/netutil"
	"github.com/ewkzcz/pocketdesk/server/internal/security"
	"github.com/ewkzcz/pocketdesk/server/internal/store"
)

/** computerRoutes：管理已配对的电脑并转发文件与会话操作。 */
func (s *Server) computerRoutes(mux *http.ServeMux) {
	mux.Handle("POST /admin/api/computers", computerOrigin(s.connectComputer))
	mux.Handle("DELETE /admin/api/computers/{peer}", computerOrigin(s.forgetComputer))
	routes := http.NewServeMux()
	s.deviceRoutes(routes, "/admin/computers/{peer}", func(http.HandlerFunc) http.Handler {
		return http.HandlerFunc(s.computerProxy)
	})
	for _, method := range []string{"GET", "POST", "PUT", "PATCH", "DELETE", "OPTIONS"} {
		mux.Handle(method+" /admin/computers/", computerOrigin(routes.ServeHTTP))
	}
}

func computerOrigin(next http.HandlerFunc) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		scheme := "http"
		if r.TLS != nil {
			scheme = "https"
		}
		if origin := r.Header.Get("Origin"); origin != "" && origin != scheme+"://"+r.Host {
			http.Error(w, "forbidden", http.StatusForbidden)
			return
		}
		next.ServeHTTP(w, r)
	})
}

type computerTicket struct {
	Version     int      `json:"v"`
	Name        string   `json:"n"`
	Addresses   []string `json:"a"`
	Port        int      `json:"p"`
	Fingerprint string   `json:"f"`
	Code        string   `json:"c"`
}

var errComputerCertificate = errors.New("电脑证书与连接串不一致")

func readComputerTicket(text string) (computerTicket, error) {
	var ticket computerTicket
	invalid := errf(400, "bad_ticket", "连接串无效，请从目标电脑重新复制")
	raw, ok := strings.CutPrefix(strings.TrimSpace(text), "PD1:")
	if !ok || len(raw) > 8192 {
		return ticket, invalid
	}
	data, err := base64.RawURLEncoding.DecodeString(raw)
	if err != nil || json.Unmarshal(data, &ticket) != nil {
		return ticket, invalid
	}
	ticket.Fingerprint = strings.ToLower(ticket.Fingerprint)
	fp, err := hex.DecodeString(ticket.Fingerprint)
	if err != nil || len(fp) != 32 || ticket.Version != 1 || ticket.Port < 1 || ticket.Port > 65535 ||
		len(ticket.Code) != 9 || len(ticket.Addresses) == 0 {
		return ticket, invalid
	}
	for _, address := range ticket.Addresses {
		ip := net.ParseIP(address)
		if ip == nil || netutil.Classify(ip) == "" {
			return ticket, invalid
		}
	}
	return ticket, nil
}

func computerTransport(fingerprint string) *http.Transport {
	return &http.Transport{
		Proxy:                 nil,
		DialContext:           (&net.Dialer{Timeout: 5 * time.Second, KeepAlive: 30 * time.Second}).DialContext,
		TLSHandshakeTimeout:   5 * time.Second,
		ResponseHeaderTimeout: 300 * time.Second,
		TLSClientConfig: &tls.Config{
			MinVersion: tls.VersionTLS12,
			// 自签名证书依照配对串中的完整指纹校验。
			InsecureSkipVerify: true,
			VerifyConnection: func(state tls.ConnectionState) error {
				cert := state.PeerCertificates[0]
				now := time.Now()
				if !security.EqualConstant(security.Fingerprint(cert.Raw), fingerprint) || now.Before(cert.NotBefore) || now.After(cert.NotAfter) {
					return errComputerCertificate
				}
				return nil
			},
		},
	}
}

func dialFirstAddr(ctx context.Context, network string, addrs []string, timeout time.Duration) (net.Conn, string, error) {
	type res struct {
		conn net.Conn
		addr string
		err  error
	}
	dialCtx, cancel := context.WithTimeout(ctx, timeout)
	defer cancel()
	ch := make(chan res, len(addrs))
	var wg sync.WaitGroup
	for _, a := range addrs {
		addr := a
		wg.Add(1)
		go func() {
			defer wg.Done()
			c, err := (&net.Dialer{Timeout: timeout, KeepAlive: 30 * time.Second}).DialContext(dialCtx, network, addr)
			select {
			case ch <- res{conn: c, addr: addr, err: err}:
			default:
				if c != nil {
					_ = c.Close()
				}
			}
		}()
	}
	go func() {
		wg.Wait()
		close(ch)
	}()
	var lastErr error
	for r := range ch {
		if r.err == nil && r.conn != nil {
			cancel()
			go func() {
				for rem := range ch {
					if rem.conn != nil {
						_ = rem.conn.Close()
					}
				}
			}()
			return r.conn, r.addr, nil
		}
		if r.err != nil {
			lastErr = r.err
		}
	}
	if lastErr == nil {
		lastErr = errors.New("unreachable")
	}
	return nil, "", lastErr
}

func (s *Server) setPeerCandidates(peer store.ComputerPeer) {
	s.peerMu.Lock()
	defer s.peerMu.Unlock()
	if s.peerAddrs == nil {
		s.peerAddrs = map[string][]string{}
	}
	if s.peerActive == nil {
		s.peerActive = map[string]string{}
	}
	list := make([]string, 0, len(peer.Addresses)+1)
	seen := map[string]struct{}{}
	for _, a := range append([]string{peer.Address}, peer.Addresses...) {
		a = strings.TrimSpace(a)
		if a == "" {
			continue
		}
		if _, ok := seen[a]; ok {
			continue
		}
		seen[a] = struct{}{}
		list = append(list, a)
	}
	s.peerAddrs[peer.Fingerprint] = list
	if peer.Address != "" {
		s.peerActive[peer.Fingerprint] = peer.Address
	}
}

func (s *Server) peerCandidates(ctx context.Context, fp string) []string {
	s.peerMu.Lock()
	active := s.peerActive[fp]
	cached := append([]string(nil), s.peerAddrs[fp]...)
	s.peerMu.Unlock()
	if len(cached) == 0 && s.Store != nil {
		if p, err := s.Store.ComputerPeer(ctx, fp); err == nil {
			s.setPeerCandidates(p)
			s.peerMu.Lock()
			active = s.peerActive[fp]
			cached = append([]string(nil), s.peerAddrs[fp]...)
			s.peerMu.Unlock()
		}
	}
	out := make([]string, 0, len(cached)+1)
	seen := map[string]struct{}{}
	if active != "" {
		seen[active] = struct{}{}
		out = append(out, active)
	}
	for _, a := range cached {
		if _, ok := seen[a]; ok {
			continue
		}
		seen[a] = struct{}{}
		out = append(out, a)
	}
	return out
}

func (s *Server) recordWinningPeerAddr(fp, addr string) {
	if addr == "" {
		return
	}
	s.peerMu.Lock()
	if s.peerActive == nil {
		s.peerActive = map[string]string{}
	}
	prev := s.peerActive[fp]
	s.peerActive[fp] = addr
	s.peerMu.Unlock()
	if prev != addr && s.Store != nil {
		go func() {
			ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
			defer cancel()
			_ = s.Store.UpdateComputerAddresses(ctx, fp, addr, nil)
		}()
	}
}

func (s *Server) computerTransportFor(fp string) *http.Transport {
	s.peerMu.Lock()
	if s.peerTransports == nil {
		s.peerTransports = map[string]*http.Transport{}
	}
	if tr, ok := s.peerTransports[fp]; ok {
		s.peerMu.Unlock()
		return tr
	}
	tr := computerTransport(fp)
	tr.DialContext = func(ctx context.Context, network, addr string) (net.Conn, error) {
		candidates := s.peerCandidates(ctx, fp)
		if len(candidates) == 0 && addr != "" {
			candidates = []string{addr}
		}
		if len(candidates) == 0 {
			return nil, errors.New("no peer address")
		}
		if len(candidates) == 1 {
			d := &net.Dialer{Timeout: 6 * time.Second, KeepAlive: 30 * time.Second}
			return d.DialContext(ctx, network, candidates[0])
		}
		firstCtx, cancelFirst := context.WithTimeout(ctx, 2500*time.Millisecond)
		conn, err := (&net.Dialer{Timeout: 2500 * time.Millisecond, KeepAlive: 30 * time.Second}).DialContext(firstCtx, network, candidates[0])
		cancelFirst()
		if err == nil {
			return conn, nil
		}
		if ctx.Err() != nil {
			return nil, ctx.Err()
		}
		winConn, winAddr, err2 := dialFirstAddr(ctx, network, candidates[1:], 5*time.Second)
		if err2 != nil {
			return nil, err2
		}
		s.recordWinningPeerAddr(fp, winAddr)
		return winConn, nil
	}
	s.peerTransports[fp] = tr
	s.peerMu.Unlock()
	return tr
}

func (s *Server) dropPeerTransport(fp string) {
	s.peerMu.Lock()
	tr := s.peerTransports[fp]
	delete(s.peerTransports, fp)
	delete(s.peerAddrs, fp)
	delete(s.peerActive, fp)
	delete(s.peerHostAt, fp)
	s.peerMu.Unlock()
	if tr != nil {
		tr.CloseIdleConnections()
	}
}

func (s *Server) peerHostRefreshDue(fp string) bool {
	s.peerMu.Lock()
	defer s.peerMu.Unlock()
	if s.peerHostAt == nil {
		s.peerHostAt = map[string]time.Time{}
	}
	if time.Since(s.peerHostAt[fp]) < 10*time.Minute {
		return false
	}
	s.peerHostAt[fp] = time.Now()
	return true
}

func (s *Server) refreshPeerAddresses(ctx context.Context, peer store.ComputerPeer) {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, "https://"+peer.Address+"/api/host", nil)
	if err != nil {
		return
	}
	req.Header.Set("Authorization", "Bearer "+peer.Token)
	client := &http.Client{Transport: s.computerTransportFor(peer.Fingerprint), Timeout: 8 * time.Second}
	res, err := client.Do(req)
	if err != nil {
		return
	}
	defer res.Body.Close()
	if res.StatusCode != http.StatusOK {
		return
	}
	var hostInfo struct {
		Port      int            `json:"port"`
		Addresses []netutil.Addr `json:"addresses"`
	}
	if json.NewDecoder(io.LimitReader(res.Body, 64<<10)).Decode(&hostInfo) != nil || hostInfo.Port < 1 || hostInfo.Port > 65535 {
		return
	}
	var list []string
	for _, a := range hostInfo.Addresses {
		if ip := net.ParseIP(a.IP); ip != nil && netutil.Classify(ip) != "" {
			list = append(list, netutil.HostPort(a.IP, hostInfo.Port))
		}
	}
	if len(list) == 0 {
		return
	}
	if err := s.Store.UpdateComputerAddresses(ctx, peer.Fingerprint, "", list); err == nil {
		if updated, err := s.Store.ComputerPeer(ctx, peer.Fingerprint); err == nil {
			s.setPeerCandidates(updated)
		}
	}
}

/** connectComputer：核对证书，提交配对请求，保存目标电脑签发的令牌。 */
func (s *Server) connectComputer(w http.ResponseWriter, r *http.Request) {
	var in struct {
		Ticket string `json:"ticket"`
	}
	r.Body = http.MaxBytesReader(w, r.Body, 12<<10)
	if err := readJSON(r, &in); err != nil {
		writeErr(w, r, err)
		return
	}
	ticket, err := readComputerTicket(in.Ticket)
	if err != nil {
		writeErr(w, r, err)
		return
	}
	if ticket.Fingerprint == s.Identity.Fingerprint {
		writeErr(w, r, errf(400, "same_computer", "请粘贴另一台电脑的连接串"))
		return
	}
	transport := computerTransport(ticket.Fingerprint)
	defer transport.CloseIdleConnections()
	client := &http.Client{
		Transport: transport,
		Timeout:   300 * time.Second,
		CheckRedirect: func(*http.Request, []*http.Request) error {
			return http.ErrUseLastResponse
		},
	}
	payload, _ := json.Marshal(map[string]string{
		"code": ticket.Code, "name": s.Cfg.Get().HostName,
		"platform": runtime.GOOS, "installId": s.Identity.Fingerprint,
	})
	certMismatch := false
	for _, ip := range ticket.Addresses {
		address := netutil.HostPort(ip, ticket.Port)
		endpoint := url.URL{Scheme: "https", Host: address}
		if err := probeComputer(r.Context(), client, endpoint); err != nil {
			certMismatch = certMismatch || errors.Is(err, errComputerCertificate)
			continue
		}
		endpoint.Path = "/api/pair"
		req, err := http.NewRequestWithContext(r.Context(), http.MethodPost, endpoint.String(), bytes.NewReader(payload))
		if err != nil {
			writeErr(w, r, err)
			return
		}
		req.Header.Set("Content-Type", "application/json")
		res, err := client.Do(req)
		if err != nil {
			writeErr(w, r, errf(502, "computer_offline", "连接中断，请重新连接电脑"))
			return
		}
		var result struct {
			Token   string                `json:"token"`
			Host    struct{ Name string } `json:"host"`
			Code    string                `json:"code"`
			Message string                `json:"message"`
		}
		decodeErr := json.NewDecoder(io.LimitReader(res.Body, 16<<10)).Decode(&result)
		res.Body.Close()
		if res.StatusCode != http.StatusOK && decodeErr == nil && result.Message != "" && res.StatusCode >= 400 {
			writeErr(w, r, errf(res.StatusCode, result.Code, result.Message))
			return
		}
		if res.StatusCode != http.StatusOK || decodeErr != nil || result.Token == "" {
			writeErr(w, r, errf(502, "pair_failed", "配对失败"))
			return
		}
		name := result.Host.Name
		if name == "" {
			name = ticket.Name
		}
		var allAddrs []string
		for _, candidate := range ticket.Addresses {
			allAddrs = append(allAddrs, netutil.HostPort(candidate, ticket.Port))
		}
		peer := store.ComputerPeer{Fingerprint: ticket.Fingerprint, Name: name, Address: address, Addresses: allAddrs, Token: result.Token}
		if err := s.Store.SaveComputer(r.Context(), peer); err != nil {
			writeErr(w, r, err)
			return
		}
		s.setPeerCandidates(peer)
		writeJSON(w, 201, peer)
		return
	}
	if certMismatch {
		writeErr(w, r, errf(502, "cert_mismatch", "电脑证书与连接串不一致，请重新复制"))
		return
	}
	writeErr(w, r, errf(502, "computer_offline", "连接不到对方电脑，请检查局域网或 Tailscale 连接"))
}

func probeComputer(ctx context.Context, client *http.Client, endpoint url.URL) error {
	ctx, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()
	endpoint.Path = "/api/host"
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, endpoint.String(), nil)
	if err != nil {
		return err
	}
	res, err := client.Do(req)
	if err != nil {
		return err
	}
	res.Body.Close()
	if res.StatusCode != http.StatusUnauthorized {
		return errors.New("目标电脑未接受配对")
	}
	return nil
}

/** forgetComputer：移除本机上的电脑连接。 */
func (s *Server) forgetComputer(w http.ResponseWriter, r *http.Request) {
	peerID := r.PathValue("peer")
	if err := s.Store.ForgetComputer(r.Context(), peerID); err != nil {
		writeErr(w, r, err)
		return
	}
	s.dropPeerTransport(peerID)
	w.WriteHeader(http.StatusNoContent)
}

/** computerProxy：使用已保存的设备凭证访问目标电脑。 */
func (s *Server) computerProxy(w http.ResponseWriter, r *http.Request) {
	peer, err := s.Store.ComputerPeer(r.Context(), r.PathValue("peer"))
	if err != nil {
		writeErr(w, r, err)
		return
	}
	s.setPeerCandidates(peer)
	if s.peerHostRefreshDue(peer.Fingerprint) {
		go func(p store.ComputerPeer) {
			ctx, cancel := context.WithTimeout(context.Background(), 8*time.Second)
			defer cancel()
			s.refreshPeerAddresses(ctx, p)
		}(peer)
	}
	prefix := "/admin/computers/" + peer.Fingerprint
	path := strings.TrimPrefix(r.URL.Path, prefix)
	if path == r.URL.Path {
		http.NotFound(w, r)
		return
	}
	if strings.HasPrefix(path, "/api/preview/port") || path == "/api/preview/web" || path == "/api/document-ai/provider" {
		writeErr(w, r, errf(403, "not_available", "请在目标电脑上打开"))
		return
	}
	target := &url.URL{Scheme: "https", Host: peer.Address}
	transport := s.computerTransportFor(peer.Fingerprint)
	proxy := &httputil.ReverseProxy{
		Transport: transport,
		Rewrite: func(p *httputil.ProxyRequest) {
			p.SetURL(target)
			p.Out.URL.Path = path
			p.Out.URL.RawPath = ""
			p.Out.Header.Del("Cookie")
			p.Out.Header.Del("X-PD-Key")
			p.Out.Header.Del("Referer")
			p.Out.Header.Set("Authorization", "Bearer "+peer.Token)
		},
		ModifyResponse: func(res *http.Response) error {
			if res.StatusCode == http.StatusSwitchingProtocols {
				return nil
			}
			if res.StatusCode == http.StatusUnauthorized {
				_ = res.Body.Close()
				body := `{"code":"computer_unauthorized","message":"对方电脑已取消连接授权，请移除后重新配对"}`
				res.Body = io.NopCloser(strings.NewReader(body))
				res.ContentLength = int64(len(body))
				res.Header.Set("Content-Type", "application/json; charset=utf-8")
				res.Header.Set("Content-Length", strconv.Itoa(len(body)))
			}
			for key := range res.Header {
				switch key {
				case "Content-Type", "Content-Length", "Content-Encoding", "Etag", "Content-Range", "Accept-Ranges", "Content-Disposition",
					"X-Pd-Display-Id", "X-Pd-Logical-Width", "X-Pd-Logical-Height", "X-Pd-Image-Width", "X-Pd-Image-Height":
				default:
					delete(res.Header, key)
				}
			}
			res.Header.Set("Cache-Control", "no-store")
			res.Header.Set("Content-Security-Policy", "sandbox; default-src 'none'")
			res.Header.Set("X-Content-Type-Options", "nosniff")
			res.Header.Set("Referrer-Policy", "no-referrer")
			media := strings.ToLower(strings.TrimSpace(strings.Split(res.Header.Get("Content-Type"), ";")[0]))
			switch media {
			case "application/json", "text/event-stream", "text/plain", "application/pdf", "image/jpeg", "image/png", "image/gif", "image/webp",
				"image/bmp", "image/avif", "video/mp4", "video/webm", "audio/mpeg", "audio/wav", "audio/ogg":
			default:
				res.Header.Set("Content-Type", "application/octet-stream")
			}
			return nil
		},
		FlushInterval: -1,
		ErrorHandler: func(w http.ResponseWriter, r *http.Request, _ error) {
			writeErr(w, r, errf(502, "computer_offline", "连接不到对方电脑，请检查连接后重试"))
		},
	}
	proxy.ServeHTTP(w, r)
}
