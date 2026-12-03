/**
 * AGY 代理探测与注入测试：覆盖已有环境跳过、macOS/Windows 系统代理与 YAML 配置解析、本地端口协议探测与 ACP 子进程注入。
 */
package agent

import (
	"bufio"
	"context"
	"io"
	"net"
	"slices"
	"strconv"
	"strings"
	"testing"
)

func TestHasProxyEnvAndBuildProxyEnv(t *testing.T) {
	// 1、已有非空代理变量时跳过，空值不视为已配置
	if hasProxyEnv([]string{"HTTP_PROXY=", "https_proxy=  ", "NO_PROXY=localhost"}) {
		t.Fatal("空代理环境变量不应判定为已配置")
	}
	if !hasProxyEnv([]string{"https_proxy=http://127.0.0.1:7890"}) {
		t.Fatal("小写 https_proxy 应判定为已配置")
	}
	if got := autoProxyEnv(context.Background(), []string{"HTTPS_PROXY=http://127.0.0.1:7890"}, nil); len(got) != 0 {
		t.Fatalf("已有代理时不应重复生成: %v", got)
	}

	// 2、合并既有 NO_PROXY 并输出大小写成对变量
	env := buildProxyEnv(
		proxyConfig{httpURL: "http://127.0.0.1:7897", httpsURL: "http://127.0.0.1:7897", allURL: "socks5h://127.0.0.1:7897", noProxy: "*.internal"},
		[]string{"NO_PROXY=10.0.0.0/8,localhost"},
		nil,
	)
	for _, want := range []string{
		"HTTP_PROXY=http://127.0.0.1:7897",
		"http_proxy=http://127.0.0.1:7897",
		"HTTPS_PROXY=http://127.0.0.1:7897",
		"https_proxy=http://127.0.0.1:7897",
		"ALL_PROXY=socks5h://127.0.0.1:7897",
		"all_proxy=socks5h://127.0.0.1:7897",
		"NO_PROXY=localhost,127.0.0.1,::1,*.internal,10.0.0.0/8",
		"no_proxy=localhost,127.0.0.1,::1,*.internal,10.0.0.0/8",
	} {
		if !slices.Contains(env, want) {
			t.Fatalf("缺少期望环境变量 %q，实际: %v", want, env)
		}
	}
}

func TestParseScutilProxy(t *testing.T) {
	// 1、同时启用 HTTP、HTTPS、SOCKS 与 ExceptionsList
	cfg, extra := parseScutilProxy(`
<dictionary> {
  ExceptionsList : <array> {
    0 : 127.0.0.1
    1 : *.local
    2 : <local>
  }
  HTTPEnable : 1
  HTTPPort : 7897
  HTTPProxy : 127.0.0.1
  HTTPSEnable : 1
  HTTPSPort : 7897
  HTTPSProxy : 127.0.0.1
  SOCKSEnable : 1
  SOCKSPort : 7897
  SOCKSProxy : 127.0.0.1
}
`)
	if cfg.httpURL != "http://127.0.0.1:7897" || cfg.httpsURL != "http://127.0.0.1:7897" || cfg.allURL != "socks5h://127.0.0.1:7897" {
		t.Fatalf("scutil 解析结果异常: %+v", cfg)
	}
	if cfg.noProxy != "127.0.0.1,*.local" || len(extra) != 0 {
		t.Fatalf("scutil 例外或 PAC 异常: noProxy=%q extra=%v", cfg.noProxy, extra)
	}

	// 2、仅启用本机 PAC 时提取端口供探测
	cfg2, extra2 := parseScutilProxy(`
<dictionary> {
  HTTPEnable : 0
  HTTPSEnable : 0
  ProxyAutoConfigEnable : 1
  ProxyAutoConfigURLString : http://127.0.0.1:6152/proxy.pac
  SOCKSEnable : 0
}
`)
	if !cfg2.empty() || !slices.Equal(extra2, []int{6152}) {
		t.Fatalf("PAC 解析异常: cfg=%+v extra=%v", cfg2, extra2)
	}
}

func TestParseWindowsProxy(t *testing.T) {
	// 1、单一地址格式
	c1 := parseWindowsProxy("127.0.0.1:7897", "localhost;10.*;<local>")
	if c1.httpURL != "http://127.0.0.1:7897" || c1.httpsURL != "http://127.0.0.1:7897" || c1.allURL != "http://127.0.0.1:7897" || c1.noProxy != "localhost,10.*" {
		t.Fatalf("Windows 单地址解析异常: %+v", c1)
	}

	// 2、分协议格式并升级 socks5:// 为 socks5h://
	c2 := parseWindowsProxy("http=127.0.0.1:7890;https=127.0.0.1:7890;socks=socks5://127.0.0.1:7891", "")
	if c2.httpURL != "http://127.0.0.1:7890" || c2.httpsURL != "http://127.0.0.1:7890" || c2.allURL != "socks5h://127.0.0.1:7891" {
		t.Fatalf("Windows 分协议解析异常: %+v", c2)
	}
}

func TestParseYAMLProxyPorts(t *testing.T) {
	yaml := `
# Clash Verge config
port: 7890
socks-port: "7891"
mixed-port: 17897 # custom port
verge_mixed_port: 27897
proxies:
  - name: node1
    port: 443
`
	got := parseYAMLProxyPorts(yaml)
	want := []int{17897, 27897, 7890, 7891}
	if !slices.Equal(got, want) {
		t.Fatalf("YAML 端口提取异常 got=%v want=%v", got, want)
	}
}

func TestProbeLocalProxyPortAndSelection(t *testing.T) {
	// 1、启动假服务：mixed-port、纯 HTTP 代理、纯 SOCKS5 代理、需认证 SOCKS5、普通 404 Web 服务
	mixedPort := startTestServer(t, func(c net.Conn) {
		defer c.Close()
		br := bufio.NewReader(c)
		b, err := br.Peek(1)
		if err != nil {
			return
		}
		if b[0] == 0x05 {
			_, _ = c.Write([]byte{0x05, 0x00})
			return
		}
		line, _ := br.ReadString('\n')
		if strings.HasPrefix(line, "CONNECT ") {
			_, _ = io.WriteString(c, "HTTP/1.1 200 Connection established\r\n\r\n")
		}
	})
	httpOnlyPort := startTestServer(t, func(c net.Conn) {
		defer c.Close()
		br := bufio.NewReader(c)
		line, _ := br.ReadString('\n')
		if strings.HasPrefix(line, "CONNECT ") {
			_, _ = io.WriteString(c, "HTTP/1.1 200 Connection established\r\n\r\n")
		}
	})
	socksOnlyPort := startTestServer(t, func(c net.Conn) {
		defer c.Close()
		var buf [3]byte
		if _, err := io.ReadFull(c, buf[:]); err == nil && buf[0] == 0x05 {
			_, _ = c.Write([]byte{0x05, 0x00})
		}
	})
	authSocksPort := startTestServer(t, func(c net.Conn) {
		defer c.Close()
		var buf [3]byte
		if _, err := io.ReadFull(c, buf[:]); err == nil && buf[0] == 0x05 {
			_, _ = c.Write([]byte{0x05, 0x02})
		}
	})
	plainWebPort := startTestServer(t, func(c net.Conn) {
		defer c.Close()
		_, _ = io.WriteString(c, "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\n\r\n")
	})

	ctx := context.Background()
	rm := probeLocalProxyPort(ctx, "127.0.0.1", mixedPort, false)
	if !rm.http || !rm.socks {
		t.Fatalf("mixed-port 探测失败: %+v", rm)
	}
	rh := probeLocalProxyPort(ctx, "127.0.0.1", httpOnlyPort, false)
	if !rh.http || rh.socks {
		t.Fatalf("纯 HTTP 代理探测失败: %+v", rh)
	}
	rs := probeLocalProxyPort(ctx, "127.0.0.1", socksOnlyPort, false)
	if rs.http || !rs.socks {
		t.Fatalf("纯 SOCKS5 代理探测失败: %+v", rs)
	}
	ra := probeLocalProxyPort(ctx, "127.0.0.1", authSocksPort, false)
	if ra.http || ra.socks {
		t.Fatalf("需认证 SOCKS5 不应被选用: %+v", ra)
	}
	rw := probeLocalProxyPort(ctx, "127.0.0.1", plainWebPort, true)
	if rw.http || rw.socks {
		t.Fatalf("普通 Web 服务不应误判为代理: %+v", rw)
	}

	// 2、端口选择：存在 mixed-port 时优先选用，否则组合 HTTP 与 SOCKS5
	selMixed := selectBestProbeResult([]portProbeResult{rh, rm, rs})
	wantHTTP := "http://127.0.0.1:" + strconv.Itoa(mixedPort)
	wantSOCKS := "socks5h://127.0.0.1:" + strconv.Itoa(mixedPort)
	if selMixed.httpURL != wantHTTP || selMixed.httpsURL != wantHTTP || selMixed.allURL != wantSOCKS {
		t.Fatalf("mixed-port 选择异常: %+v", selMixed)
	}
	selSplit := selectBestProbeResult([]portProbeResult{rh, rs})
	if selSplit.httpURL != "http://127.0.0.1:"+strconv.Itoa(httpOnlyPort) || selSplit.allURL != "socks5h://127.0.0.1:"+strconv.Itoa(socksOnlyPort) {
		t.Fatalf("分离端口组合异常: %+v", selSplit)
	}
}

func TestFilterReachableProxy(t *testing.T) {
	livePort := startTestServer(t, func(c net.Conn) { c.Close() })
	deadPort := unusedLocalPort(t)
	liveURL := "http://127.0.0.1:" + strconv.Itoa(livePort)
	deadURL := "http://127.0.0.1:" + strconv.Itoa(deadPort)

	got := filterReachableProxy(context.Background(), proxyConfig{httpURL: deadURL, httpsURL: liveURL})
	if got.httpURL != liveURL || got.httpsURL != liveURL || got.allURL != liveURL {
		t.Fatalf("不可达过滤与兜底异常: %+v", got)
	}
	if !filterReachableProxy(context.Background(), proxyConfig{httpURL: deadURL}).empty() {
		t.Fatal("全部不可达时应返回空配置")
	}
}

func TestACPDriverAGYProxyInjection(t *testing.T) {
	orig := resolveAGYProxyEnv
	t.Cleanup(func() { resolveAGYProxyEnv = orig })

	// 1、AGY 启动时自动注入探测到的代理环境变量
	var called int
	resolveAGYProxyEnv = func(_ context.Context, baseEnv, extraEnv []string) []string {
		called++
		return buildProxyEnv(proxyConfig{
			httpURL:  "http://127.0.0.1:7897",
			httpsURL: "http://127.0.0.1:7897",
			allURL:   "socks5h://127.0.0.1:7897",
		}, baseEnv, extraEnv)
	}

	opt := fakeOpts(t, "acp-proxy")
	p, err := (ACPDriver{Name: KindAGY}).Start(context.Background(), opt)
	if err != nil {
		t.Fatal(err)
	}
	defer p.Close()
	if called != 1 {
		t.Fatalf("AGY 应触发代理探测一次，实际 %d", called)
	}
	if err := p.Send(context.Background(), Message{Text: "env"}); err != nil {
		t.Fatal(err)
	}
	evs := collect(t, p)
	done, ok := find(evs, EvDone)
	if !ok {
		t.Fatalf("未收到输出事件: %v", types(evs))
	}
	text, _ := done.Data["text"].(string)
	for _, want := range []string{
		"HTTP=http://127.0.0.1:7897",
		"HTTPS=http://127.0.0.1:7897",
		"ALL=socks5h://127.0.0.1:7897",
		"http=http://127.0.0.1:7897",
		"https=http://127.0.0.1:7897",
		"all=socks5h://127.0.0.1:7897",
		"NO=localhost,127.0.0.1,::1",
		"no=localhost,127.0.0.1,::1",
	} {
		if !strings.Contains(text, want) {
			t.Fatalf("AGY 子进程缺少 %q，实际输出 %q", want, text)
		}
	}

	// 2、其他 ACP Agent（如 DSH）不自动注入 AGY 代理
	called = 0
	p2, err := (ACPDriver{Name: KindDSH}).Start(context.Background(), opt)
	if err != nil {
		t.Fatal(err)
	}
	defer p2.Close()
	if called != 0 {
		t.Fatalf("DSH 不应触发 AGY 代理探测，实际 %d", called)
	}
}

/** startTestServer：在随机空闲回环端口启动一个短生命周期测试服务 */
func startTestServer(t *testing.T, handle func(net.Conn)) int {
	t.Helper()
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { ln.Close() })
	go func() {
		for {
			c, err := ln.Accept()
			if err != nil {
				return
			}
			go handle(c)
		}
	}()
	return ln.Addr().(*net.TCPAddr).Port
}

/** unusedLocalPort：获取一个当前未监听的本地端口 */
func unusedLocalPort(t *testing.T) int {
	t.Helper()
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	port := ln.Addr().(*net.TCPAddr).Port
	ln.Close()
	return port
}
