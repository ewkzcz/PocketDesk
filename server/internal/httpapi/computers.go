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
	"strings"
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
		DialContext:           (&net.Dialer{Timeout: 3 * time.Second, KeepAlive: 30 * time.Second}).DialContext,
		TLSHandshakeTimeout:   4 * time.Second,
		ResponseHeaderTimeout: 130 * time.Second,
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
		Timeout:   135 * time.Second,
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
		peer := store.ComputerPeer{Fingerprint: ticket.Fingerprint, Name: name, Address: address, Token: result.Token}
		if err := s.Store.SaveComputer(r.Context(), peer); err != nil {
			writeErr(w, r, err)
			return
		}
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
	if err := s.Store.ForgetComputer(r.Context(), r.PathValue("peer")); err != nil {
		writeErr(w, r, err)
		return
	}
	w.WriteHeader(http.StatusNoContent)
}

/** computerProxy：使用已保存的设备凭证访问目标电脑。 */
func (s *Server) computerProxy(w http.ResponseWriter, r *http.Request) {
	peer, err := s.Store.ComputerPeer(r.Context(), r.PathValue("peer"))
	if err != nil {
		writeErr(w, r, err)
		return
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
	transport := computerTransport(peer.Fingerprint)
	defer transport.CloseIdleConnections()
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
