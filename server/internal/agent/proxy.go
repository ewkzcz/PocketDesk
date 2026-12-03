/**
 * AGY 代理自动探测：在未显式配置代理环境变量时，按系统代理、常见代理客户端配置与本地端口协议探测的顺序自动补全代理环境，实现免 TUN 使用。
 */
package agent

import (
	"bufio"
	"context"
	"io"
	"net"
	"net/url"
	"os"
	"path/filepath"
	"runtime"
	"strconv"
	"strings"
	"sync"
	"time"
)

const (
	defaultNoProxy    = "localhost,127.0.0.1,::1"
	proxyProbeTimeout = 150 * time.Millisecond
	proxyMaxConfig    = 64 * 1024
)

/** defaultProxyPorts：常见代理客户端默认监听端口（按常见度排序） */
var defaultProxyPorts = []int{
	7897,  // Clash Verge Rev / Mihomo Party 默认 mixed-port
	7890,  // Clash / Clash for Windows / ClashX / Mihomo 默认端口
	7891,  // Clash 默认 socks-port
	10809, // v2rayN / v2rayA 默认 HTTP 端口
	10808, // v2rayN / v2rayA 默认 SOCKS 端口
	1082,  // Shadowrocket 本地代理端口
	1081,
	1080,  // 通用 SOCKS5 默认端口
	6152,  // Surge HTTP 端口
	6153,  // Surge SOCKS 端口
	2080,  // NekoBox / Sing-box
	2081,
	12334, // Hiddify 混合端口
	12335,
	8118, // Privoxy
	8889, // v2rayU
}

/** proxyConfig：探测到的代理地址集合 */
type proxyConfig struct {
	httpURL  string
	httpsURL string
	allURL   string
	noProxy  string
}

/** empty：是否未探测到任何代理地址 */
func (c proxyConfig) empty() bool {
	return c.httpURL == "" && c.httpsURL == "" && c.allURL == ""
}

/**
 * autoProxyEnv：为 AGY 生成需要补齐的代理环境变量
 *
 * 处理流程：
 * 1、已有代理环境变量时直接返回空，不覆盖用户设置
 * 2、优先读取并校验系统代理，其次探测本地代理端口
 * 3、组装大小写成对的代理与直连例外环境变量
 */
func autoProxyEnv(ctx context.Context, baseEnv, extraEnv []string) []string {
	// 1、检查现有环境
	if hasProxyEnv(baseEnv) || hasProxyEnv(extraEnv) {
		return nil
	}
	if ctx == nil {
		ctx = context.Background()
	}
	pctx, cancel := context.WithTimeout(ctx, 1500*time.Millisecond)
	defer cancel()

	// 2、先看系统代理，不可用再探测本地端口
	cfg, extraPorts := systemProxy(pctx)
	cfg = filterReachableProxy(pctx, cfg)
	if cfg.empty() {
		cfg = detectLocalProxy(pctx, extraPorts)
	}
	if cfg.empty() {
		return nil
	}

	// 3、组装环境变量
	return buildProxyEnv(cfg, baseEnv, extraEnv)
}

/** hasProxyEnv：环境列表里是否已配置非空代理变量 */
func hasProxyEnv(env []string) bool {
	for _, kv := range env {
		k, v, ok := strings.Cut(kv, "=")
		if !ok || strings.TrimSpace(v) == "" {
			continue
		}
		switch strings.ToUpper(k) {
		case "HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY":
			return true
		}
	}
	return false
}

/** filterReachableProxy：过滤掉不可达的代理地址，避免系统残留的失效设置阻塞连接 */
func filterReachableProxy(ctx context.Context, cfg proxyConfig) proxyConfig {
	// 1、逐项检查各协议代理地址
	okMap := map[string]bool{}
	check := func(raw string) string {
		if raw == "" {
			return ""
		}
		if ok, seen := okMap[raw]; seen {
			if ok {
				return raw
			}
			return ""
		}
		hp := proxyHostPort(raw)
		ok := hp != "" && dialTCP(ctx, hp)
		okMap[raw] = ok
		if ok {
			return raw
		}
		return ""
	}
	cfg.httpURL = check(cfg.httpURL)
	cfg.httpsURL = check(cfg.httpsURL)
	cfg.allURL = check(cfg.allURL)

	// 2、仅有单项协议时补齐 HTTPS/HTTP 兜底
	if cfg.httpsURL == "" {
		if cfg.httpURL != "" {
			cfg.httpsURL = cfg.httpURL
		} else if cfg.allURL != "" {
			cfg.httpsURL = cfg.allURL
		}
	}
	if cfg.httpURL == "" {
		if cfg.httpsURL != "" {
			cfg.httpURL = cfg.httpsURL
		} else if cfg.allURL != "" {
			cfg.httpURL = cfg.allURL
		}
	}
	if cfg.allURL == "" {
		if cfg.httpsURL != "" {
			cfg.allURL = cfg.httpsURL
		} else if cfg.httpURL != "" {
			cfg.allURL = cfg.httpURL
		}
	}
	return cfg
}

/** proxyHostPort：从代理 URL 中提取 host:port */
func proxyHostPort(raw string) string {
	u, err := url.Parse(raw)
	if err != nil || u.Host == "" {
		return ""
	}
	if u.Port() != "" {
		return u.Host
	}
	switch strings.ToLower(u.Scheme) {
	case "https":
		return net.JoinHostPort(u.Hostname(), "443")
	case "socks5", "socks5h", "socks":
		return net.JoinHostPort(u.Hostname(), "1080")
	default:
		return net.JoinHostPort(u.Hostname(), "80")
	}
}

/** dialTCP：短超时检测目标地址 TCP 是否可达 */
func dialTCP(ctx context.Context, addr string) bool {
	d := net.Dialer{Timeout: proxyProbeTimeout}
	c, err := d.DialContext(ctx, "tcp", addr)
	if err != nil {
		return false
	}
	c.Close()
	return true
}

/** portProbeResult：单个端口的协议探测结果 */
type portProbeResult struct {
	port  int
	http  bool
	socks bool
}

/**
 * detectLocalProxy：从常见代理配置和默认端口中并行探测本机可用代理
 *
 * 处理流程：
 * 1、合并 PAC 端口、代理软件配置端口与内置常见端口并去重
 * 2、并行对各端口执行 SOCKS5 与 HTTP CONNECT 握手验证
 * 3、按优先级优先选用同端口双协议（mixed-port），其次组合 HTTP 与 SOCKS5 端口
 */
func detectLocalProxy(ctx context.Context, extraPorts []int) proxyConfig {
	// 1、汇总候选端口
	cfgPorts := localProxyConfigPorts()
	trusted := map[int]bool{}
	for _, p := range extraPorts {
		trusted[p] = true
	}
	for _, p := range cfgPorts {
		trusted[p] = true
	}
	for _, p := range defaultProxyPorts {
		trusted[p] = true
	}
	candidates := uniqueValidPorts(extraPorts, cfgPorts, defaultProxyPorts)
	if len(candidates) == 0 {
		return proxyConfig{}
	}

	// 2、并行探测协议支持情况
	results := make([]portProbeResult, len(candidates))
	var wg sync.WaitGroup
	for i, port := range candidates {
		wg.Add(1)
		go func(idx, p int) {
			defer wg.Done()
			results[idx] = probeLocalProxyPort(ctx, "127.0.0.1", p, trusted[p])
		}(i, port)
	}
	wg.Wait()

	// 3、按优先级选出最佳端口组合
	return selectBestProbeResult(results)
}

/** selectBestProbeResult：从按优先级排列的探测结果中挑选最佳代理配置 */
func selectBestProbeResult(results []portProbeResult) proxyConfig {
	var firstHTTP, firstSOCKS int
	for _, r := range results {
		if r.http && r.socks {
			httpURL := "http://127.0.0.1:" + strconv.Itoa(r.port)
			socksURL := "socks5h://127.0.0.1:" + strconv.Itoa(r.port)
			return proxyConfig{httpURL: httpURL, httpsURL: httpURL, allURL: socksURL}
		}
		if r.http && firstHTTP == 0 {
			firstHTTP = r.port
		}
		if r.socks && firstSOCKS == 0 {
			firstSOCKS = r.port
		}
	}
	var cfg proxyConfig
	if firstHTTP > 0 {
		u := "http://127.0.0.1:" + strconv.Itoa(firstHTTP)
		cfg.httpURL, cfg.httpsURL = u, u
		cfg.allURL = u
	}
	if firstSOCKS > 0 {
		u := "socks5h://127.0.0.1:" + strconv.Itoa(firstSOCKS)
		cfg.allURL = u
		if cfg.httpURL == "" {
			cfg.httpURL, cfg.httpsURL = u, u
		}
	}
	return cfg
}

/** probeLocalProxyPort：对本机端口同时检测免认证 SOCKS5 与 HTTP CONNECT 能力 */
func probeLocalProxyPort(ctx context.Context, host string, port int, acceptGatewayErr bool) portProbeResult {
	addr := net.JoinHostPort(host, strconv.Itoa(port))
	res := portProbeResult{port: port}
	// 先快速确认 TCP 是否在监听，未监听端口直接返回，避免无谓二次连接
	if !dialTCP(ctx, addr) {
		return res
	}
	res.socks = probeSOCKS5(ctx, addr)
	res.http = probeHTTPProxy(ctx, addr, acceptGatewayErr)
	return res
}

/** probeSOCKS5：发送免认证 SOCKS5 握手并校验服务端返回 \x05\x00 */
func probeSOCKS5(ctx context.Context, addr string) bool {
	d := net.Dialer{Timeout: proxyProbeTimeout}
	c, err := d.DialContext(ctx, "tcp", addr)
	if err != nil {
		return false
	}
	defer c.Close()
	_ = c.SetDeadline(time.Now().Add(proxyProbeTimeout))
	if _, err := c.Write([]byte{0x05, 0x01, 0x00}); err != nil {
		return false
	}
	var buf [2]byte
	if _, err := io.ReadFull(c, buf[:]); err != nil {
		return false
	}
	return buf[0] == 0x05 && buf[1] == 0x00
}

/** probeHTTPProxy：发送本地无效端口的 CONNECT 请求以识别 HTTP 代理 */
func probeHTTPProxy(ctx context.Context, addr string, acceptGatewayErr bool) bool {
	d := net.Dialer{Timeout: proxyProbeTimeout}
	c, err := d.DialContext(ctx, "tcp", addr)
	if err != nil {
		return false
	}
	defer c.Close()
	_ = c.SetDeadline(time.Now().Add(proxyProbeTimeout))
	if _, err := io.WriteString(c, "CONNECT 127.0.0.1:0 HTTP/1.1\r\nHost: 127.0.0.1:0\r\n\r\n"); err != nil {
		return false
	}
	line, err := bufio.NewReaderSize(c, 256).ReadString('\n')
	if err != nil && len(line) == 0 {
		return false
	}
	return isHTTPProxyStatus(line, acceptGatewayErr)
}

/** isHTTPProxyStatus：判断 CONNECT 响应状态行是否来自 HTTP 代理 */
func isHTTPProxyStatus(statusLine string, acceptGatewayErr bool) bool {
	fields := strings.Fields(statusLine)
	if len(fields) < 2 || !strings.HasPrefix(strings.ToUpper(fields[0]), "HTTP/1.") {
		return false
	}
	code, err := strconv.Atoi(fields[1])
	if err != nil {
		return false
	}
	if code == 200 {
		return true
	}
	return acceptGatewayErr && (code == 502 || code == 503)
}

/** uniqueValidPorts：按输入顺序合并并去重合法端口号 */
func uniqueValidPorts(groups ...[]int) []int {
	var out []int
	seen := map[int]bool{}
	for _, g := range groups {
		for _, p := range g {
			if p <= 0 || p > 65535 || seen[p] {
				continue
			}
			seen[p] = true
			out = append(out, p)
		}
	}
	return out
}

/** localProxyConfigPorts：从常见代理软件的本地配置文件中提取监听端口 */
func localProxyConfigPorts() []int {
	home, _ := os.UserHomeDir()
	var files []string
	switch runtime.GOOS {
	case "darwin":
		if home != "" {
			sup := filepath.Join(home, "Library", "Application Support")
			files = append(files,
				filepath.Join(sup, "io.github.clash-verge-rev.clash-verge-rev", "verge.yaml"),
				filepath.Join(sup, "io.github.clash-verge-rev.clash-verge-rev", "clash-verge.yaml"),
				filepath.Join(sup, "mihomo-party", "config.yaml"),
				filepath.Join(sup, "mihomo-party", "profile", "config.yaml"),
				filepath.Join(sup, "clash-nyanpasu", "clash-nyanpasu.yaml"),
			)
		}
	case "windows":
		if appData := os.Getenv("APPDATA"); appData != "" {
			files = append(files,
				filepath.Join(appData, "io.github.clash-verge-rev.clash-verge-rev", "verge.yaml"),
				filepath.Join(appData, "io.github.clash-verge-rev.clash-verge-rev", "clash-verge.yaml"),
				filepath.Join(appData, "mihomo-party", "config.yaml"),
				filepath.Join(appData, "clash-nyanpasu", "clash-nyanpasu.yaml"),
			)
		}
	default:
		if home != "" {
			share := filepath.Join(home, ".local", "share")
			files = append(files,
				filepath.Join(share, "io.github.clash-verge-rev.clash-verge-rev", "verge.yaml"),
				filepath.Join(share, "io.github.clash-verge-rev.clash-verge-rev", "clash-verge.yaml"),
			)
		}
	}
	if home != "" {
		files = append(files,
			filepath.Join(home, ".config", "mihomo", "config.yaml"),
			filepath.Join(home, ".config", "clash.meta", "config.yaml"),
			filepath.Join(home, ".config", "clash", "config.yaml"),
		)
	}
	var ports []int
	for _, f := range files {
		raw, err := readPrefix(f, proxyMaxConfig)
		if err != nil {
			continue
		}
		ports = append(ports, parseYAMLProxyPorts(raw)...)
	}
	return uniqueValidPorts(ports)
}

/** readPrefix：只读取文件前 maxBytes 字节，避免大型代理规则配置拖慢读取 */
func readPrefix(path string, maxBytes int64) (string, error) {
	f, err := os.Open(path)
	if err != nil {
		return "", err
	}
	defer f.Close()
	b, err := io.ReadAll(io.LimitReader(f, maxBytes))
	if err != nil {
		return "", err
	}
	return string(b), nil
}

/** parseYAMLProxyPorts：从 Clash/Mihomo 等 YAML 片段中提取 mixed-port、port 与 socks-port */
func parseYAMLProxyPorts(content string) []int {
	var mixed, http, socks []int
	sc := bufio.NewScanner(strings.NewReader(content))
	for sc.Scan() {
		line := strings.TrimSpace(sc.Text())
		if line == "" || strings.HasPrefix(line, "#") {
			continue
		}
		if idx := strings.IndexByte(line, '#'); idx >= 0 {
			line = strings.TrimSpace(line[:idx])
		}
		k, v, ok := strings.Cut(line, ":")
		if !ok {
			continue
		}
		key := strings.TrimSpace(k)
		// 进入节点或规则段落后不再有顶层端口配置，提前结束扫描
		if key == "proxies" || key == "proxy-groups" || key == "rules" {
			break
		}
		val := strings.Trim(strings.TrimSpace(v), `"'`)
		port, err := strconv.Atoi(val)
		if err != nil || port <= 0 || port > 65535 {
			continue
		}
		switch key {
		case "mixed-port", "verge_mixed_port":
			mixed = append(mixed, port)
		case "port", "verge_port":
			http = append(http, port)
		case "socks-port", "verge_socks_port":
			socks = append(socks, port)
		}
	}
	return uniqueValidPorts(mixed, http, socks)
}

/** pacLocalPort：若 PAC 地址指向本机回环地址则提取其端口，用于辅助探测 */
func pacLocalPort(pacURL string) int {
	u, err := url.Parse(strings.TrimSpace(pacURL))
	if err != nil {
		return 0
	}
	host := strings.ToLower(u.Hostname())
	if host != "127.0.0.1" && host != "localhost" && host != "::1" {
		return 0
	}
	port, err := strconv.Atoi(u.Port())
	if err != nil || port <= 0 || port > 65535 {
		return 0
	}
	return port
}

/** buildProxyEnv：把代理配置编码为大小写成对的环境变量列表 */
func buildProxyEnv(cfg proxyConfig, baseEnv, extraEnv []string) []string {
	var out []string
	if cfg.httpURL != "" {
		out = append(out, "HTTP_PROXY="+cfg.httpURL, "http_proxy="+cfg.httpURL)
	}
	if cfg.httpsURL != "" {
		out = append(out, "HTTPS_PROXY="+cfg.httpsURL, "https_proxy="+cfg.httpsURL)
	}
	if cfg.allURL != "" {
		out = append(out, "ALL_PROXY="+cfg.allURL, "all_proxy="+cfg.allURL)
	}
	if noProxy := mergeNoProxy(cfg.noProxy, existingEnvVal("NO_PROXY", baseEnv, extraEnv)); noProxy != "" {
		out = append(out, "NO_PROXY="+noProxy, "no_proxy="+noProxy)
	}
	return out
}

/** existingEnvVal：按环境变量名（不区分大小写）从多组环境中取最后一个非空值 */
func existingEnvVal(key string, groups ...[]string) string {
	var val string
	for _, g := range groups {
		for _, kv := range g {
			k, v, ok := strings.Cut(kv, "=")
			if !ok || !strings.EqualFold(k, key) {
				continue
			}
			if trimmed := strings.TrimSpace(v); trimmed != "" {
				val = trimmed
			}
		}
	}
	return val
}

/** mergeNoProxy：合并默认回环、系统例外与现有 NO_PROXY 列表 */
func mergeNoProxy(lists ...string) string {
	var items []string
	seen := map[string]bool{}
	add := func(raw string) {
		for _, part := range strings.Split(raw, ",") {
			p := strings.TrimSpace(part)
			if p == "" || p == "<local>" {
				continue
			}
			low := strings.ToLower(p)
			if seen[low] {
				continue
			}
			seen[low] = true
			items = append(items, p)
		}
	}
	add(defaultNoProxy)
	for _, l := range lists {
		add(l)
	}
	return strings.Join(items, ",")
}

/** formatProxyURL：补齐代理协议前缀与端口 */
func formatProxyURL(scheme, host, port string) string {
	host = strings.TrimSpace(host)
	port = strings.TrimSpace(port)
	if host == "" {
		return ""
	}
	if strings.Contains(host, "://") {
		return host
	}
	if port != "" && port != "0" {
		return scheme + "://" + net.JoinHostPort(host, port)
	}
	return scheme + "://" + host
}

/**
 * parseScutilProxy：解析 macOS `scutil --proxy` 输出
 *
 * 处理流程：
 * 1、按行提取字典键值与 ExceptionsList 数组项
 * 2、仅在对应 Enable 开关为 1 时组装 HTTP / HTTPS / SOCKS5 代理地址
 * 3、提取本机 PAC 端口供后续回退探测
 */
func parseScutilProxy(out string) (proxyConfig, []int) {
	vals := map[string]string{}
	var exceptions []string
	inExceptions := false

	// 1、解析字典与例外列表
	sc := bufio.NewScanner(strings.NewReader(out))
	for sc.Scan() {
		line := strings.TrimSpace(sc.Text())
		if inExceptions {
			if line == "}" {
				inExceptions = false
				continue
			}
			if _, v, ok := strings.Cut(line, ":"); ok {
				if item := strings.TrimSpace(v); item != "" && item != "<local>" {
					exceptions = append(exceptions, item)
				}
			}
			continue
		}
		if strings.HasPrefix(line, "ExceptionsList") && strings.Contains(line, "<array>") {
			inExceptions = true
			continue
		}
		k, v, ok := strings.Cut(line, ":")
		if !ok {
			continue
		}
		key := strings.TrimSpace(k)
		val := strings.TrimSpace(v)
		if key != "" && val != "" {
			vals[key] = val
		}
	}

	// 2、组装已启用的协议代理
	var cfg proxyConfig
	if vals["HTTPEnable"] == "1" {
		cfg.httpURL = formatProxyURL("http", vals["HTTPProxy"], vals["HTTPPort"])
	}
	if vals["HTTPSEnable"] == "1" {
		cfg.httpsURL = formatProxyURL("http", vals["HTTPSProxy"], vals["HTTPSPort"])
	}
	if vals["SOCKSEnable"] == "1" {
		cfg.allURL = formatProxyURL("socks5h", vals["SOCKSProxy"], vals["SOCKSPort"])
	}
	if len(exceptions) > 0 {
		cfg.noProxy = strings.Join(exceptions, ",")
	}

	// 3、PAC 本机端口辅助探测
	var extra []int
	if vals["ProxyAutoConfigEnable"] == "1" {
		if p := pacLocalPort(vals["ProxyAutoConfigURLString"]); p > 0 {
			extra = append(extra, p)
		}
	}
	return cfg, extra
}

/**
 * parseWindowsProxy：解析 Windows Internet Settings 注册表 ProxyServer 与 ProxyOverride
 *
 * 处理流程：
 * 1、支持单一地址（如 127.0.0.1:7897）与分协议列表（如 http=...;https=...;socks=...）
 * 2、将分号分隔的 ProxyOverride 转换为逗号分隔的 NO_PROXY 列表
 */
func parseWindowsProxy(server, override string) proxyConfig {
	server = strings.TrimSpace(server)
	if server == "" {
		return proxyConfig{}
	}
	var cfg proxyConfig
	// 1、解析 ProxyServer
	if !strings.Contains(server, "=") {
		u := ensureProxyScheme("http", server)
		cfg.httpURL, cfg.httpsURL, cfg.allURL = u, u, u
	} else {
		for _, part := range strings.Split(server, ";") {
			proto, addr, ok := strings.Cut(strings.TrimSpace(part), "=")
			if !ok {
				continue
			}
			addr = strings.TrimSpace(addr)
			if addr == "" {
				continue
			}
			switch strings.ToLower(strings.TrimSpace(proto)) {
			case "http":
				cfg.httpURL = ensureProxyScheme("http", addr)
			case "https":
				cfg.httpsURL = ensureProxyScheme("http", addr)
			case "socks", "socks5":
				cfg.allURL = ensureProxyScheme("socks5h", addr)
			}
		}
	}

	// 2、解析 ProxyOverride
	if override = strings.TrimSpace(override); override != "" {
		var items []string
		for _, part := range strings.Split(override, ";") {
			p := strings.TrimSpace(part)
			if p == "" || strings.EqualFold(p, "<local>") {
				continue
			}
			items = append(items, p)
		}
		cfg.noProxy = strings.Join(items, ",")
	}
	return cfg
}

/** ensureProxyScheme：为缺少协议头的代理地址补上默认协议；socks5:// 统一升级为 socks5h:// 以远程解析域名 */
func ensureProxyScheme(defaultScheme, raw string) string {
	raw = strings.TrimSpace(raw)
	if raw == "" {
		return ""
	}
	if strings.Contains(raw, "://") {
		if strings.HasPrefix(strings.ToLower(raw), "socks5://") {
			return "socks5h://" + raw[len("socks5://"):]
		}
		if strings.HasPrefix(strings.ToLower(raw), "socks://") {
			return "socks5h://" + raw[len("socks://"):]
		}
		return raw
	}
	return defaultScheme + "://" + raw
}
